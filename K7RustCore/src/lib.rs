use std::ffi::{c_char, c_void, CStr};
use std::net::IpAddr;
use std::sync::{Mutex, OnceLock};
use std::time::Duration;

use idevice::core_device_proxy::CoreDeviceProxy;
use idevice::dvt::location_simulation::LocationSimulationClient;
use idevice::dvt::remote_server::RemoteServerClient;
use idevice::pairing_file::PairingFile;
use idevice::provider::TcpProvider;
use idevice::rsd::RsdHandshake;
use idevice::{IdeviceService, RsdService};
use tokio::runtime::{Builder, Runtime};
use tokio::sync::{mpsc, oneshot};

static RUNTIME: OnceLock<Runtime> = OnceLock::new();
static LAST_ERROR: OnceLock<Mutex<String>> = OnceLock::new();

fn runtime() -> &'static Runtime {
    RUNTIME.get_or_init(|| {
        #[allow(deprecated)]
        let _ = rustls::crypto::ring::default_provider().install_default();
        Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
            .expect("Failed to initialize K7RustCore Tokio runtime")
    })
}

fn last_error_lock() -> &'static Mutex<String> {
    LAST_ERROR.get_or_init(|| Mutex::new(String::new()))
}

fn set_last_error(msg: impl Into<String>) {
    if let Ok(mut guard) = last_error_lock().lock() {
        *guard = msg.into();
    }
}

fn clear_last_error() {
    set_last_error("");
}

enum SimCommand {
    Set {
        latitude: f64,
        longitude: f64,
        reply: oneshot::Sender<Result<(), String>>,
    },
    Clear {
        reply: oneshot::Sender<Result<(), String>>,
    },
    Shutdown {
        reply: oneshot::Sender<()>,
    },
}

struct K7SessionHandle {
    tx: mpsc::Sender<SimCommand>,
}

fn read_c_str(ptr: *const c_char, name: &str) -> Result<String, String> {
    if ptr.is_null() {
        return Err(format!("Null pointer passed for {name}"));
    }
    let cstr = unsafe { CStr::from_ptr(ptr) };
    cstr.to_str()
        .map(|s| s.to_owned())
        .map_err(|e| format!("Invalid UTF-8 in {name}: {e}"))
}

#[no_mangle]
pub extern "C" fn k7_idevice_validate_pairing(pairing_path: *const c_char) -> i32 {
    clear_last_error();
    let _ = runtime();

    let path = match read_c_str(pairing_path, "pairing_path") {
        Ok(p) => p,
        Err(e) => {
            set_last_error(e);
            return -1;
        }
    };

    match PairingFile::read_from_file(&path) {
        Ok(_) => 0,
        Err(e) => {
            set_last_error(format!(
                "Invalid iOS pairing file ({e}). Import a valid .mobiledevicepairing / .plist file generated for this device."
            ));
            -2
        }
    }
}

#[no_mangle]
pub extern "C" fn k7_idevice_session_open(
    pairing_path: *const c_char,
    host_ip: *const c_char,
    out_handle: *mut *mut c_void,
) -> i32 {
    clear_last_error();
    if out_handle.is_null() {
        set_last_error("out_handle pointer is null");
        return -1;
    }

    let path = match read_c_str(pairing_path, "pairing_path") {
        Ok(p) => p,
        Err(e) => {
            set_last_error(e);
            return -1;
        }
    };

    let host_str = match read_c_str(host_ip, "host_ip") {
        Ok(h) => h,
        Err(e) => {
            set_last_error(e);
            return -1;
        }
    };

    let ip_addr: IpAddr = match host_str.parse() {
        Ok(ip) => ip,
        Err(e) => {
            set_last_error(format!("Invalid loopback host IP '{host_str}': {e}"));
            return -2;
        }
    };

    let pairing_file = match PairingFile::read_from_file(&path) {
        Ok(pf) => pf,
        Err(e) => {
            set_last_error(format!(
                "Could not load pairing file: {e}. Import a real .mobiledevicepairing / .plist file first."
            ));
            return -3;
        }
    };

    let rt = runtime();
    let (tx, rx) = mpsc::channel::<SimCommand>(32);
    let (ready_tx, ready_rx) = oneshot::channel::<Result<(), String>>();

    // Run the CoreDeviceProxy + RSD + DVT actor on a dedicated OS thread with a
    // current_thread Tokio runtime (`block_on`), avoiding rustc's Send/HRTB limitation
    // on `RsdService::connect_rsd` inside `tokio::spawn`.
    std::thread::spawn(move || {
        let local_rt = match Builder::new_current_thread().enable_all().build() {
            Ok(r) => r,
            Err(e) => {
                let _ = ready_tx.send(Err(format!("Failed to start session runtime: {e}")));
                return;
            }
        };
        local_rt.block_on(run_session_actor(ip_addr, pairing_file, rx, ready_tx));
    });

    match rt.block_on(ready_rx) {
        Ok(Ok(())) => {
            let boxed = Box::new(K7SessionHandle { tx });
            unsafe {
                *out_handle = Box::into_raw(boxed) as *mut c_void;
            }
            0
        }
        Ok(Err(err_msg)) => {
            set_last_error(err_msg);
            -4
        }
        Err(_) => {
            set_last_error("RSD actor task terminated unexpectedly during handshake.");
            -5
        }
    }
}

async fn run_session_actor(
    ip_addr: IpAddr,
    pairing_file: PairingFile,
    mut rx: mpsc::Receiver<SimCommand>,
    ready_tx: oneshot::Sender<Result<(), String>>,
) {
    let provider = TcpProvider {
        addr: ip_addr,
        scope_id: None,
        pairing_file,
        label: "K7Location".to_string(),
    };

    // 1. Connect to CoreDeviceProxy over K7Tunnel loopback (port 62078 -> CDTunnel)
    let proxy = match tokio::time::timeout(
        Duration::from_secs(12),
        CoreDeviceProxy::connect(&provider),
    )
    .await
    {
        Ok(Ok(p)) => p,
        Ok(Err(e)) => {
            let _ = ready_tx.send(Err(format!(
                "CoreDeviceProxy connect failed ({e}). Ensure K7Tunnel VPN is ON, Developer Mode is enabled, and the pairing file belongs to this iPhone."
            )));
            return;
        }
        Err(_) => {
            let _ = ready_tx.send(Err(
                "Timed out connecting to lockdownd/CoreDeviceProxy (10.7.0.3:62078). Turn ON K7Tunnel VPN first."
                    .to_string(),
            ));
            return;
        }
    };

    let rsd_port = proxy.tunnel_info().server_rsd_port;

    // 2. Spin up in-process jktcp software IPv6/TCP tunnel inside CoreDeviceProxy
    let adapter = match proxy.create_software_tunnel() {
        Ok(a) => a,
        Err(e) => {
            let _ = ready_tx.send(Err(format!("Failed to create software tunnel: {e}")));
            return;
        }
    };
    let mut adapter = adapter.to_async_handle();

    // 3. Connect to RSD port and run RemoteXPC RSD handshake (iOS 17, 18, 26+)
    let rsd_stream = match tokio::time::timeout(
        Duration::from_secs(10),
        adapter.connect(rsd_port),
    )
    .await
    {
        Ok(Ok(s)) => s,
        Ok(Err(e)) => {
            let _ = ready_tx.send(Err(format!("RSD tunnel connect failed: {e}")));
            return;
        }
        Err(_) => {
            let _ = ready_tx.send(Err("Timed out connecting to RSD service.".to_string()));
            return;
        }
    };

    let mut handshake = match tokio::time::timeout(
        Duration::from_secs(10),
        RsdHandshake::new(rsd_stream),
    )
    .await
    {
        Ok(Ok(h)) => h,
        Ok(Err(e)) => {
            let _ = ready_tx.send(Err(format!("RSD handshake failed: {e}")));
            return;
        }
        Err(_) => {
            let _ = ready_tx.send(Err("Timed out during RSD handshake.".to_string()));
            return;
        }
    };

    // 4. Open DVT RemoteServerClient over RSD (requires Developer Mode + mounted DDI)
    let mut remote_server = match tokio::time::timeout(
        Duration::from_secs(10),
        RemoteServerClient::connect_rsd(&mut adapter, &mut handshake),
    )
    .await
    {
        Ok(Ok(rs)) => rs,
        Ok(Err(e)) => {
            let _ = ready_tx.send(Err(format!(
                "DVT RemoteServer unavailable ({e}). Enable Developer Mode and ensure Developer Disk Image (DDI) is mounted."
            )));
            return;
        }
        Err(_) => {
            let _ = ready_tx.send(Err(
                "Timed out connecting to DVT RemoteServer over RSD.".to_string(),
            ));
            return;
        }
    };

    if let Err(e) = remote_server.read_message(0).await {
        let _ = ready_tx.send(Err(format!("DVT handshake read failed: {e}")));
        return;
    }

    // 5. Open LocationSimulationClient channel on DVT RemoteServer
    let mut loc_client = match LocationSimulationClient::new(&mut remote_server).await {
        Ok(c) => c,
        Err(e) => {
            let _ = ready_tx.send(Err(format!(
                "LocationSimulation channel failed ({e}). Verify Developer Mode is ON."
            )));
            return;
        }
    };

    let _ = ready_tx.send(Ok(()));

    // 6. Actor loop owns the live DVT & LocationSimulation channel cleanly on this thread
    while let Some(cmd) = rx.recv().await {
        match cmd {
            SimCommand::Set {
                latitude,
                longitude,
                reply,
            } => {
                let res = loc_client
                    .set(latitude, longitude)
                    .await
                    .map_err(|e| format!("LocationSimulation set failed: {e}"));
                let _ = reply.send(res);
            }
            SimCommand::Clear { reply } => {
                let res = loc_client
                    .clear()
                    .await
                    .map_err(|e| format!("LocationSimulation clear failed: {e}"));
                let _ = reply.send(res);
            }
            SimCommand::Shutdown { reply } => {
                let _ = loc_client.clear().await;
                let _ = reply.send(());
                break;
            }
        }
    }
}

#[no_mangle]
pub extern "C" fn k7_idevice_set_location(
    handle: *mut c_void,
    latitude: f64,
    longitude: f64,
) -> i32 {
    clear_last_error();
    if handle.is_null() {
        set_last_error("Session handle is null");
        return -1;
    }

    let session = unsafe { &*(handle as *const K7SessionHandle) };
    let (reply_tx, reply_rx) = oneshot::channel();
    let rt = runtime();

    let send_res = rt.block_on(async {
        session
            .tx
            .send(SimCommand::Set {
                latitude,
                longitude,
                reply: reply_tx,
            })
            .await
    });

    if send_res.is_err() {
        set_last_error("RSD location session channel closed.");
        return -2;
    }

    match rt.block_on(async { tokio::time::timeout(Duration::from_secs(6), reply_rx).await }) {
        Ok(Ok(Ok(()))) => 0,
        Ok(Ok(Err(e))) => {
            set_last_error(e);
            -3
        }
        Ok(Err(_)) => {
            set_last_error("RSD location session dropped reply.");
            -4
        }
        Err(_) => {
            set_last_error("Timed out pushing coordinate to iOS LocationSimulation.");
            -5
        }
    }
}

#[no_mangle]
pub extern "C" fn k7_idevice_clear_location(handle: *mut c_void) -> i32 {
    clear_last_error();
    if handle.is_null() {
        return 0;
    }

    let session = unsafe { &*(handle as *const K7SessionHandle) };
    let (reply_tx, reply_rx) = oneshot::channel();
    let rt = runtime();

    if rt
        .block_on(session.tx.send(SimCommand::Clear { reply: reply_tx }))
        .is_err()
    {
        return -1;
    }

    match rt.block_on(async { tokio::time::timeout(Duration::from_secs(5), reply_rx).await }) {
        Ok(Ok(Ok(()))) => 0,
        Ok(Ok(Err(e))) => {
            set_last_error(e);
            -2
        }
        _ => -3,
    }
}

#[no_mangle]
pub extern "C" fn k7_idevice_session_close(handle: *mut c_void) {
    if handle.is_null() {
        return;
    }
    let session = unsafe { Box::from_raw(handle as *mut K7SessionHandle) };
    let (reply_tx, reply_rx) = oneshot::channel();
    let rt = runtime();
    if rt
        .block_on(session.tx.send(SimCommand::Shutdown { reply: reply_tx }))
        .is_ok()
    {
        let _ = rt.block_on(async { tokio::time::timeout(Duration::from_secs(3), reply_rx).await });
    }
}

#[no_mangle]
pub extern "C" fn k7_idevice_copy_last_error(buffer: *mut c_char, buffer_len: usize) -> usize {
    if buffer.is_null() || buffer_len == 0 {
        return 0;
    }
    let msg = last_error_lock()
        .lock()
        .map(|g| g.clone())
        .unwrap_or_default();
    let bytes = msg.as_bytes();
    let copy_len = bytes.len().min(buffer_len - 1);
    unsafe {
        std::ptr::copy_nonoverlapping(bytes.as_ptr(), buffer as *mut u8, copy_len);
        *buffer.add(copy_len) = 0;
    }
    copy_len
}
