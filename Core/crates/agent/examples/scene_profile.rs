//! Synthetic benchmark for the portable scene logic. Excludes AX enumeration,
//! the language model, JSON transport and actual event dispatch.
//! Run with cargo run --release -p fuyaagent --example scene_profile
use fuyaagent::{Raw, Scene, Snapshot};
use std::hint::black_box;
use std::time::Instant;

fn fixture(count: usize, visible: usize) -> Snapshot {
    let mut s = Snapshot {
        app: "Registrar".into(),
        window: "Class report".into(),
        ..Default::default()
    };
    s.elements.push(Raw {
        role: "AXWindow".into(),
        shown: true,
        enabled: true,
        ..Default::default()
    });
    for i in 0..count {
        let label = match i % 4 {
            0 => format!("Row {i} / 本学期课程 {i}"),
            1 => format!("Student ID {i:05}"),
            2 => format!("Full name {i:05}"),
            _ => String::from("Export"),
        };
        let (role, edit, press) = match i % 4 {
            0 => ("AXRow", false, true),
            1 => ("AXStaticText", false, false),
            2 => ("AXTextField", true, false),
            _ => ("AXButton", false, true),
        };
        s.elements.push(Raw {
            role: role.into(),
            label,
            enabled: true,
            shown: i < visible,
            edit,
            press,
            parent: Some(if i % 4 == 0 { 0 } else { i / 4 * 4 + 1 }),
            ..Default::default()
        });
    }
    s
}

fn measure(mut op: impl FnMut(), rounds: usize) -> String {
    let mut us = Vec::with_capacity(rounds);
    for _ in 0..5 {
        op();
    }
    for _ in 0..rounds {
        let start = Instant::now();
        op();
        us.push(start.elapsed().as_secs_f64() * 1e6);
    }
    us.sort_by(f64::total_cmp);
    format!("{:.1}/{:.1}", us[rounds / 2], us[rounds * 95 / 100])
}

fn main() {
    println!("nodes visible update p50/p95 us | describe p50/p95 us | find p50/p95 us");
    for (n, shown) in [(80, 80), (500, 500), (3500, 3500), (3500, 80)] {
        let mut scene = Scene::default();
        let snap = fixture(n, shown);
        let update = measure(
            || {
                black_box(scene.update(black_box(&snap)));
            },
            60,
        );
        let describe = measure(
            || {
                black_box(scene.tell(black_box("Export the result of 本学期课程 64"), 1800));
            },
            60,
        );
        let find = measure(
            || {
                black_box(scene.find(black_box("Full name 00022")));
            },
            60,
        );
        println!("{n} {shown} {update} {describe} {find}");
    }
}
