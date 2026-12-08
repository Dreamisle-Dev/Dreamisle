use std::ffi::CStr;
use std::os::raw::c_char;
use std::path::PathBuf;

use once_cell::sync::OnceCell;

use crate::state::actor::PlayerHandle;
use crate::state::storage::default_data_dir;

static GLOBAL_PLAYER: OnceCell<PlayerHandle> = OnceCell::new();

/// Idempotently initialize or retrieve the process-wide Rust audio engine singleton.
/// Safe for native platform services (Android Foreground Service / iOS Audio Host) AND
/// Flutter FRB clients to attach and detach independently without restarting playback.
pub fn ensure_global_player(data_dir: Option<PathBuf>) -> &'static PlayerHandle {
    GLOBAL_PLAYER.get_or_init(|| {
        let dir = data_dir.unwrap_or_else(default_data_dir);
        PlayerHandle::start(dir)
    })
}

pub fn get_global_player() -> Option<&'static PlayerHandle> {
    GLOBAL_PLAYER.get()
}

// ── C-ABI entrypoints for iOS Swift / native hosts ───────────────────────────

#[no_mangle]
pub extern "C" fn dreamisle_engine_ensure_started(data_dir_utf8: *const c_char) {
    let dir = if data_dir_utf8.is_null() {
        None
    } else {
        unsafe { CStr::from_ptr(data_dir_utf8) }
            .to_str()
            .ok()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(PathBuf::from)
    };
    let _ = ensure_global_player(dir);
}

#[no_mangle]
pub extern "C" fn dreamisle_engine_play() {
    if let Some(h) = get_global_player() {
        h.fire_play();
    }
}

#[no_mangle]
pub extern "C" fn dreamisle_engine_pause() {
    if let Some(h) = get_global_player() {
        h.fire_pause();
    }
}

#[no_mangle]
pub extern "C" fn dreamisle_engine_toggle_play() {
    if let Some(h) = get_global_player() {
        h.fire_toggle_play();
    }
}

#[no_mangle]
pub extern "C" fn dreamisle_engine_next() {
    if let Some(h) = get_global_player() {
        h.fire_next();
    }
}

#[no_mangle]
pub extern "C" fn dreamisle_engine_previous() {
    if let Some(h) = get_global_player() {
        h.fire_previous();
    }
}

#[no_mangle]
pub extern "C" fn dreamisle_engine_seek_ms(position_ms: u64) {
    if let Some(h) = get_global_player() {
        h.fire_seek_ms(position_ms);
    }
}

// ── Android JNI entrypoints for DreamislePlaybackService & cpal/oboe ─────────
// Works even when FlutterActivity is destroyed and Dart VM is detached!
#[cfg(target_os = "android")]
mod android_jni {
    use std::ffi::c_void;

    use super::*;

    static ANDROID_CONTEXT_READY: OnceCell<()> = OnceCell::new();

    #[no_mangle]
    pub extern "system" fn JNI_OnLoad(
        _vm: *mut jni::sys::JavaVM,
        _reserved: *mut c_void,
    ) -> jni::sys::jint {
        jni::sys::JNI_VERSION_1_6
    }

    #[no_mangle]
    pub extern "system" fn Java_org_dreamisledev_dreamisle_RustEngineBridge_nativeInitAndroidContext(
        env: *mut jni::sys::JNIEnv,
        _class: jni::sys::jclass,
        context: jni::sys::jobject,
    ) {
        if env.is_null() || context.is_null() {
            return;
        }
        ANDROID_CONTEXT_READY.get_or_init(|| unsafe {
            if let Ok(jenv) = jni::JNIEnv::from_raw(env) {
                if let Ok(vm) = jenv.get_java_vm() {
                    let obj = jni::objects::JObject::from_raw(context);
                    if let Ok(global_ctx) = jenv.new_global_ref(&obj) {
                        let vm_ptr = vm.get_java_vm_pointer() as *mut c_void;
                        let ctx_ptr = global_ctx.as_raw() as *mut c_void;
                        // Keep the GlobalRef alive for the entire process lifetime for ndk-context.
                        std::mem::forget(global_ctx);
                        ndk_context::initialize_android_context(vm_ptr, ctx_ptr);
                    }
                    // `context` was passed by JVM as a borrowed local ref, must not drop it.
                    std::mem::forget(obj);
                }
            }
        });
    }

    #[no_mangle]
    pub extern "system" fn Java_org_dreamisledev_dreamisle_RustEngineBridge_nativePlay(
        _env: *mut c_void,
        _class: *mut c_void,
    ) {
        dreamisle_engine_play();
    }

    #[no_mangle]
    pub extern "system" fn Java_org_dreamisledev_dreamisle_RustEngineBridge_nativePause(
        _env: *mut c_void,
        _class: *mut c_void,
    ) {
        dreamisle_engine_pause();
    }

    #[no_mangle]
    pub extern "system" fn Java_org_dreamisledev_dreamisle_RustEngineBridge_nativeTogglePlay(
        _env: *mut c_void,
        _class: *mut c_void,
    ) {
        dreamisle_engine_toggle_play();
    }

    #[no_mangle]
    pub extern "system" fn Java_org_dreamisledev_dreamisle_RustEngineBridge_nativeNext(
        _env: *mut c_void,
        _class: *mut c_void,
    ) {
        dreamisle_engine_next();
    }

    #[no_mangle]
    pub extern "system" fn Java_org_dreamisledev_dreamisle_RustEngineBridge_nativePrevious(
        _env: *mut c_void,
        _class: *mut c_void,
    ) {
        dreamisle_engine_previous();
    }

    #[no_mangle]
    pub extern "system" fn Java_org_dreamisledev_dreamisle_RustEngineBridge_nativeSeekMs(
        _env: *mut c_void,
        _class: *mut c_void,
        position_ms: i64,
    ) {
        dreamisle_engine_seek_ms(position_ms.max(0) as u64);
    }
}
