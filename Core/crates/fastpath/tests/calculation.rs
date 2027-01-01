use fuyafastpath::{Context, Scope, resolve};

fn expect(line: &str, value: &str) {
    let t = resolve(line, &Context::default(), Scope::Auto);
    assert_eq!(t.answer.as_deref(), Some(value), "{line} {t:?}");
    assert_eq!(t.scope, Scope::Ask);
    assert!(t.parsed.commands.is_empty());
}

#[test]
fn literal_time_arithmetic_goes_both_directions() {
    for (q, a) in [
        ("25 分钟后是 14:10，现在是几点？请使用 24 小时制。", "13:45"),
        ("35分钟前是13:55，现在是几点？", "14:30"),
        ("14:10往前推25分钟是几点？", "13:45"),
        ("请问 23:58 加 5 分钟是几点？", "00:03"),
        ("下午3点20分往后推四十分钟是几点？", "16:00"),
        ("What time is 75 minutes before 00:30?", "23:15"),
        ("What is 1 hour and 35 minutes after 11:50?", "13:25"),
        (
            "If it will be 14:10 in 25 minutes, what time is it now?",
            "13:45",
        ),
        ("15 minutes before 1:00 pm", "12:45"),
        ("15 minutes after 12:00 am", "00:15"),
        ("30 minutes before 12:00 pm", "11:30"),
    ] {
        expect(q, a);
    }
}

#[test]
fn exact_decimal_math_handles_precedence_sign_and_parentheses() {
    for (q, a) in [
        (
            "What is the value of 18 × 7? Reply with only the number.",
            "126",
        ),
        ("1 + 2 * 3", "7"),
        ("Calculate (1.25 + 0.75) × -5", "-10"),
        ("请帮我算一下，0.1加0.2是多少？", "0.3"),
        ("请问一百二十三减去二十五等于多少？", "98"),
        ("十三乘以七", "91"),
        ("三十六除以九", "4"),
        ("What is 1 / 3?", "1/3"),
        ("3 ÷ 8 = ?", "0.375"),
        ("2.5% of 80", "2"),
    ] {
        expect(q, a);
    }
}

#[test]
fn no_partial_or_ambiguous_calculations() {
    for text in [
        "Type 1 + 2",
        "输入1+2",
        "联网搜 2+2",
        "打开计算器算 2+2",
        "2+2 and send",
        "2026-12-24",
        "03/12/2026",
        "123-456",
        "2+2 = 5?",
        "12:45",
        "3 minutes",
        "25 分钟后提醒我开会",
        "25分钟后是14:10，帮我定个闹钟",
        "五分钟前是谁来过？",
        "25 minutes before 25:30",
        "70 minutes after 24:70",
        "12 months before 17:20",
        "01.02+2..3",
        "10/0",
        "0/0",
        "1e8*7",
        "1+2 ➜ click Send",
        "1 2+3",
        "2/3 cup flour",
        "35%",
        "7",
        "8 +",
        "What is 1/0?",
        "0*(9/0)",
        "08:10+5",
        "请问我存了 2+3 元，利率是多少",
        "9999999999999999999999999999999999999999*100",
    ] {
        assert!(
            resolve(text, &Context::default(), Scope::Auto)
                .answer
                .is_none(),
            "{text}"
        );
    }
}

#[test]
fn format_instructions_do_not_authorize_desktop_actions() {
    for (q, a) in [
        (
            "If it is 08:12 now, what time is 55 minutes later? Use HH:MM only.",
            "09:07",
        ),
        ("If it is 00:13, what time was it 2 hours earlier?", "22:13"),
        (
            "If it is 11:32 pm now, what time will it be in 32 minutes?",
            "00:04",
        ),
        ("请问 (56 + 24) × 1.25 等于多少？只说数字。", "100"),
    ] {
        expect(q, a);
    }
    for q in [
        "If it is 27:82 now, what time is 5 minutes later? Use HH:MM only.",
        "How many boxes were ordered? Use one sentence.",
        "If it is 11:30 now, what time do I board? Answer with the time only.",
        "Do whales sleep? Reply in five words.",
        "学校本周开门吗？请简短回答。",
    ] {
        let t = resolve(q, &Context::default(), Scope::Auto);
        assert!(t.answer.is_none());
        assert_eq!(t.scope, Scope::Ask, "{q}: {t:?}");
        assert!(t.parsed.commands.is_empty());
    }
}
