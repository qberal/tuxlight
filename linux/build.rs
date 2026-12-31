//! Bindings for the C libraries of the video side: VAAPI, FFmpeg, EGL/OpenGL ES, GBM.
fn main() {
    println!("cargo:rerun-if-changed=wrapper.h");
    let mut includes = Vec::new();
    for lib in ["libva", "libva-drm", "libavcodec", "libavutil", "gbm", "egl", "glesv2", "opus"] {
        includes.extend(pkg_config::probe_library(lib).unwrap_or_else(|e| panic!("{lib}: {e}")).include_paths);
    }
    bindgen::Builder::default()
        .header("wrapper.h")
        .clang_args(includes.iter().map(|p| format!("-I{}", p.display())))
        .allowlist_function("va[A-Z].*|av_.*|avcodec_.*|gbm_.*|egl[A-Z].*|gl[A-Z].*|opus_.*")
        .allowlist_type("VA.*|AV.*|EGL.*|GL.*|PFN.*")
        .allowlist_var("OPUS_.*|VA_.*|AV_.*|EGL_.*|GL_.*")
        .blocklist_type("max_align_t")
        .derive_default(true)
        .layout_tests(false)
        .generate_comments(false)
        .generate()
        .expect("bindgen")
        .write_to_file(std::path::Path::new(&std::env::var("OUT_DIR").unwrap()).join("ffi.rs"))
        .unwrap();
}
