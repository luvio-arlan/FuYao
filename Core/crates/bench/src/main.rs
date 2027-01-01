//! `fuya-bench`：基准与对照实验的命令行入口。
//!
//! 用法：
//!   fuya-bench abi [iters]
//!   fuya-bench codec [iters] [elements]
//!   fuya-bench agent [elements]

use std::process::ExitCode;

fn arg(args: &[String], i: usize, default: usize) -> usize {
    args.get(i).and_then(|s| s.parse().ok()).unwrap_or(default)
}

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let Some(cmd) = args.first().map(String::as_str) else {
        eprintln!("usage: fuya-bench <abi|codec|agent> [args]");
        return ExitCode::from(2);
    };
    let out = match cmd {
        "abi" => {
            let iters = arg(&args, 1, 100_000);
            fuyabench::abi::run(iters).map(
                |s| serde_json::json!({"experiment": "abi_roundtrip", "iters": iters, "result": s}),
            )
        }
        "codec" => {
            let iters = arg(&args, 1, 20_000);
            let elements = arg(&args, 2, 60);
            fuyabench::codec::run(iters, elements)
                .map(|rows| serde_json::json!({"experiment": "codec_json_vs_protobuf", "iters": iters, "result": rows}))
        }
        "agent" => fuyabench::agent::run(arg(&args, 1, 5_000)),
        other => {
            eprintln!("unknown command {other}");
            return ExitCode::from(2);
        }
    };
    match out.and_then(|v| serde_json::to_string_pretty(&v).map_err(|e| e.to_string())) {
        Ok(s) => {
            println!("{s}");
            ExitCode::SUCCESS
        }
        Err(e) => {
            eprintln!("error: {e}");
            ExitCode::FAILURE
        }
    }
}
