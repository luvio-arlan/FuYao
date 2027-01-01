//! Some resultative particles are also the first character of a value.
//! Keep the same boundary in the fast parser and the model's literal check.
//! Whitespace, a colon or an opening quote always wins over this rule.

pub fn inside_word(before: &str, after: &str) -> bool {
    let Some(first) = after.chars().next() else {
        return false;
    };
    if !matches!(first, '\u{3400}'..='\u{9fff}') {
        return false;
    }
    let Some((stem, particle)) = before.char_indices().next_back() else {
        return false;
    };
    if !before[..stem].ends_with(['填', '写']) {
        return false;
    }
    let short_name = || {
        before[..stem]
            .trim_end_matches(['填', '写', '里', '中', '栏', '字'])
            .ends_with(['名', '姓'])
            && after
                .chars()
                .nth(1)
                .is_none_or(|c| "。！？；;,.，、".contains(c))
    };
    match particle {
        '上' => {
            "海饶官虞杭街城周旬午月年半学级册下期届游涨限师班高林思".contains(first) || short_name()
        }
        '成' => "都龙果绩本功就长品员熟交型语文分套都市为".contains(first) || short_name(),
        '为' => short_name(),
        _ => false,
    }
}
