fn main() {
    println!("cargo:rerun-if-changed=build.rs");
    let target = std::env::var("TARGET").unwrap_or_default();
    if target.contains("android") {
        // oboe-sys compiles C++ sources into liboboe-ext.a without linking libc++ into the cdylib.
        // Pass via cdylib-link-arg so NDK clang resolves libc++_static.a + libc++abi.a from its sysroot.
        println!("cargo:rustc-cdylib-link-arg=-Wl,--start-group");
        println!("cargo:rustc-cdylib-link-arg=-lc++_static");
        println!("cargo:rustc-cdylib-link-arg=-lc++abi");
        println!("cargo:rustc-cdylib-link-arg=-Wl,--end-group");
    }
}
