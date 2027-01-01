#![cfg_attr(not(test), allow(clippy::expect_used, clippy::panic))]

fn main() {
    println!("cargo:rerun-if-changed=proto/m0_samples.proto");
    if let Err(e) =
        prost_build::Config::new().compile_protos(&["proto/m0_samples.proto"], &["proto/"])
    {
        eprintln!("protoc failed for m0_samples.proto: {e}");
        std::process::exit(1);
    }
}
