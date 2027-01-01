//! Exact controls and explicit action limits. All front ends and the local
//! evaluator share these rules. Never pass editable values or DOM identifiers.
pub mod draft;
pub mod field;
pub mod motion;

const FIELDS: &[&[&str]] = &[
    &["标题", "title", "heading"],
    &["正文", "body", "message"],
    &["姓名", "name", "full name"],
    &["姓氏", "姓", "last name", "family name", "surname"],
    &["名", "first name", "given name"],
    &[
        "邮箱",
        "邮件地址",
        "电子邮箱",
        "电子邮件地址",
        "email",
        "email address",
        "e-mail",
        "e-mail address",
    ],
    &["电话", "电话号码", "phone", "phone number"],
    &[
        "手机",
        "手机号",
        "手机号码",
        "mobile",
        "mobile number",
        "cell phone",
    ],
    &[
        "工号",
        "员工号",
        "员工编号",
        "employee id",
        "employee number",
        "staff id",
        "staff number",
    ],
    &["学号", "学生编号", "student id", "student number"],
    &["公司", "company"],
    &["城市", "city"],
    &["所在城市", "current city"],
    &["出生地", "place of birth", "birthplace"],
    &["地址", "address"],
    &[
        "邮编",
        "邮政编码",
        "postal code",
        "postcode",
        "zip code",
        "zip",
    ],
    &["部门", "department"],
    &["备注", "comments"],
    &["搜索", "search"],
];
const BUTTONS: &[&[&str]] = &[
    &["发送", "send"],
    &["提交", "submit"],
    &["确定", "ok"],
    &["取消", "cancel"],
    &["返回", "back"],
    &["下一步", "next"],
    &["保存", "save"],
    &["预览", "preview"],
    &["导出", "export"],
    &["下载", "download"],
    &["搜索", "search"],
];

/// Trim decoration, fold ASCII presentation variants and collapse repeated
/// whitespace only. "Project 7" never becomes "Project7", nor "Project 71".
pub fn key(s: &str) -> String {
    let s = s.trim_matches(|c: char| c.is_whitespace() || "…:：*.「」“”\"".contains(c));
    let mut name = String::with_capacity(s.len());
    let mut space = false;
    for c in s.chars() {
        if c.is_whitespace() {
            space = true;
            continue;
        }
        if space && !name.is_empty() {
            name.push(' ');
        }
        space = false;
        let c = if matches!(c, '！'..='～') {
            char::from_u32(u32::from(c).saturating_sub(0xfee0)).unwrap_or(c)
        } else {
            c
        };
        name.extend(c.to_lowercase());
    }
    name
}

pub fn known_field(label: &str) -> bool {
    let k = key(label);
    FIELDS.iter().any(|set| set.contains(&k.as_str()))
}

/// One complete observation, with queries batched for form preflight.
/// Ambiguity belongs to the user. Return every equally good match.
pub fn match_controls(queries: &[String], labels: &[String], fields: bool) -> Vec<Vec<usize>> {
    if labels.len() > 65_536 || queries.len() > 64 {
        return Vec::new();
    }
    let keys: Vec<_> = labels.iter().map(|s| key(s)).collect();
    queries
        .iter()
        .map(|query| {
            let q = key(query);
            if q.is_empty() {
                return vec![];
            }
            let draft = !fields && draft::label(&q);
            let groups = if fields { FIELDS } else { BUTTONS };
            let aliases = groups.iter().find(|set| set.contains(&q.as_str()));
            let mut exact = Vec::new();
            let mut equivalent = Vec::new();
            for (i, k) in keys.iter().enumerate() {
                if k.is_empty() {
                    continue;
                }
                if *k == q || (draft && draft::label(k)) {
                    exact.push(i);
                } else if aliases.is_some_and(|set| set.contains(&k.as_str())) {
                    equivalent.push(i);
                }
            }
            if exact.is_empty() { equivalent } else { exact }
        })
        .collect()
}

#[cfg(test)]
mod test {
    use super::*;
    fn ids(q: &str, labels: &[&str], fields: bool) -> Vec<usize> {
        match_controls(
            &[q.to_owned()],
            &labels.iter().map(|x| x.to_string()).collect::<Vec<_>>(),
            fields,
        )
        .into_iter()
        .next()
        .unwrap_or_default()
    }

    #[test]
    fn only_complete_labels_are_actionable() {
        assert_eq!(
            ids("Save", &["Save and send", "Publish", "SAVE…"], false),
            [2]
        );
        assert_eq!(
            ids(
                "Project 7",
                &["Project 71", "PROJECT   7", "Project7"],
                false
            ),
            [1]
        );
        assert_eq!(
            ids(
                "保存草稿",
                &[
                    "Save and send",
                    "Save draft",
                    "保存草稿并发布",
                    "Save as draft…"
                ],
                false
            ),
            [1, 3]
        );
        assert_eq!(
            ids("ＥＭＡＩＬ", &["Email address", "Email :", "Email *"], true),
            [1, 2]
        );
        assert_eq!(
            ids(
                "电子邮箱",
                &["Email address", "School email", "Email"],
                true
            ),
            [0, 2]
        );
        assert_eq!(ids("电话", &["手机", "Phone"], true), [1]);
        assert!(ids("姓名", &["姓", "名"], true).is_empty());
        assert!(ids("邮编", &["Postal address", "Street"], true).is_empty());
        assert!(ids("...", &["…"], false).is_empty());
        assert!(ids("提交", &["Submit"], true).is_empty());
    }
}

/// Restrict candidates to a record *before* matching bilingual control
/// names. An exact button on an unrelated row cannot shadow a localized
/// equivalent in the requested row. Only non-editable group captions qualify.
pub fn match_row(
    label: &str,
    within: &str,
    labels: &[String],
    groups: &[Vec<String>],
) -> Vec<usize> {
    if labels.len() != groups.len() || labels.len() > 65_536 {
        return vec![];
    }
    let context = key(within);
    if context.is_empty() || within.trim_end().ends_with('…') {
        return vec![];
    }
    let mut rows = Vec::new();
    let mut names = Vec::new();
    for (i, (name, group)) in labels.iter().zip(groups).enumerate() {
        if group
            .iter()
            .any(|t| !t.trim_end().ends_with('…') && key(t) == context)
        {
            rows.push(i);
            names.push(name.clone());
        }
    }
    match_controls(&[label.to_owned()], &names, false)
        .into_iter()
        .flatten()
        .filter_map(|i| rows.get(i).copied())
        .collect()
}

#[cfg(test)]
mod row_tests {
    use super::*;
    #[test]
    fn nearby_rows_and_recycled_number_prefixes_never_match() {
        let labels = vec![
            "Preview".into(),
            "预览".into(),
            "Preview".into(),
            "Edit".into(),
            "Preview".into(),
        ];
        let groups = vec![
            vec!["Project 17".into()],
            vec!["Project 7".into()],
            vec!["Project 71".into()],
            vec!["Project 7".into()],
            vec!["Project 7…".into()],
        ];
        assert_eq!(match_row("Preview", "Project 7", &labels, &groups), vec![1]);
        assert_eq!(match_row("预览", "Project 71", &labels, &groups), vec![2]);
        assert!(match_row("Preview", "Project", &labels, &groups).is_empty());
        assert!(match_row("Preview", "Project 7", &labels, &groups[..2]).is_empty());
        assert!(match_row("Preview", "", &labels, &groups).is_empty());
        assert!(match_row("Preview", "Project 71…", &labels, &groups).is_empty());
    }
}
