use fuyafastpath::{Command, Context, Scope, resolve};
use serde_json::json;

#[test]
fn explicit_spreadsheet_matches_bind_only_filenames_and_heading() {
    for (utterance, key, source, target) in [
        (
            "请按编号把 Source.csv 里的对应行填入 Template.xlsx 这份登记表，保留已有的内容。",
            "编号",
            "Source.csv",
            "Template.xlsx",
        ),
        (
            "按“学号”将「班级 名单.xlsx」中的数据填到“报名表.xlsx”里，已有内容不要覆盖。",
            "学号",
            "班级 名单.xlsx",
            "报名表.xlsx",
        ),
        (
            "按ID把名单.tsv补到模板.xlsx，只填空白。",
            "ID",
            "名单.tsv",
            "模板.xlsx",
        ),
        (
            "Fill Template.xlsx from Source.csv by ID, keep existing values.",
            "ID",
            "Source.csv",
            "Template.xlsx",
        ),
        (
            "Please fill \"Spring Term.xlsx\" using Roster.xlsx matching on Student ID, only fill blanks.",
            "Student ID",
            "Roster.xlsx",
            "Spring Term.xlsx",
        ),
        (
            "Merge rows from roster.CSV into Sheet.XLSX by Email",
            "Email",
            "roster.CSV",
            "Sheet.XLSX",
        ),
    ] {
        let t = resolve(utterance, &Context::default(), Scope::Auto);
        assert_eq!(t.scope, Scope::Auto, "{utterance}");
        assert!(t.parsed.unresolved.is_empty(), "{utterance}");
        assert_eq!(
            json!(t.parsed.commands),
            json!([{
                "kind":"mergeSheet", "key":key,"source":source,"template":target
            }]),
            "{utterance}"
        );
    }
}

#[test]
fn a_spreadsheet_task_never_executes_a_guessed_path_or_part_of_a_request() {
    for utterance in [
        "请按学号将 ../名单.csv 填到 目标.xlsx",
        "按编号把 名单.csv 填入 /tmp/模板.xlsx",
        "怎么按编号把 名单.csv 填入 模板.xlsx？",
        "不要按编号把 名单.csv 填入 模板.xlsx",
        "按编号把 名单.csv 填入 模板.xlsx，然后发邮件",
        "按编号把 名单.csv 填入 模板.xlsx，覆盖原件",
        "按编号把 名单.csv 填入 模板.xlsm",
        "按编号把 名单.xlsx 填入 名单.xlsx",
        "Fill Sheet.xlsx from ~/Roster.csv by Student ID",
        "Please fill Sheet.xlsx from Roster.csv by ID and send it",
        "Fill Sheet.xlsx from Roster.csv by ID, then delete it",
        "Fill Sheet.xlsx from Roster.csv by ID and overwrite the original",
        "How do I fill Sheet.xlsx from Roster.csv by ID?",
        "Don't fill Sheet.xlsx from Roster.csv by ID",
    ] {
        let t = resolve(utterance, &Context::default(), Scope::Auto);
        assert!(
            !t.parsed
                .commands
                .iter()
                .any(|c| matches!(c, Command::MergeSheet { .. })),
            "{utterance}"
        );
    }
}

#[test]
fn attaching_or_detaching_is_local_and_never_means_deleting_a_file() {
    for (text, mode) in [
        ("添加文件", "chooseFiles"),
        ("Choose files", "chooseFiles"),
        ("使用选中的文件", "selectedFiles"),
        ("Attach selected files", "selectedFiles"),
        ("查看附件", "listFiles"),
        ("List attachments", "listFiles"),
        ("移除最后一个附件", "detachLast"),
        ("Remove last attachment", "detachLast"),
        ("清空附件", "detachAll"),
        ("Clear attachments", "detachAll"),
    ] {
        let t = resolve(text, &Context::default(), Scope::Auto);
        assert_eq!(
            json!(t.parsed.commands),
            json!([{"kind":"guide","mode":mode}]),
            "{text}"
        );
        assert!(t.parsed.unresolved.is_empty());
    }
}

#[test]
fn optional_worksheet_names_are_literal_only_and_scoped_to_one_file() {
    for text in [
        "Fill MultiForm.xlsx[Winter Term] from MultiList.xlsx[Group B] by ID",
        "Fill MultiForm.xlsx sheet “Winter Term” using MultiList.xlsx sheet “Group B” by ID",
        "按ID把MultiList.xlsx的「Group B」填入MultiForm.xlsx的「Winter Term」",
        "按 ID 将 MultiList.xlsx「Group B」里的数据填到 MultiForm.xlsx「Winter Term」里",
    ] {
        let t = resolve(text, &Context::default(), Scope::Auto);
        assert_eq!(
            json!(t.parsed.commands),
            json!([{
                "kind":"mergeSheet","key":"ID","source":"MultiList.xlsx","template":"MultiForm.xlsx",
                "sourceSheet":"Group B","sheet":"Winter Term"
            }]),
            "{text}"
        );
        assert!(t.parsed.unresolved.is_empty());
    }
    for text in [
        "Fill MultiForm.xlsx[Winter] from MultiList.csv[Group B] by ID",
        "Fill MultiForm.xlsx[] from MultiList.xlsx[Group B] by ID",
        "Fill MultiForm.xlsx[Winter Term] from MultiList.xlsx[Group B] by ID and email it",
        "Fill MultiForm.xlsx[Winter Term] from MultiList.xlsx[Group B][Group A] by ID",
        "按ID把MultiList.xlsx的「Group B」填入MultiForm.xlsx的「秋季」然后发出去",
    ] {
        let t = resolve(text, &Context::default(), Scope::Auto);
        assert!(
            !t.parsed
                .commands
                .iter()
                .any(|c| matches!(c, Command::MergeSheet { .. })),
            "{text}"
        );
    }
}

#[test]
fn named_sheet_fills_have_no_field_fallback() {
    for text in [
        "在工作表「秋季」中，B2填入林青，B3填入「00015」",
        "On sheet “秋季”, fill cell B2 with 林青, B3 with “00015”",
        "On sheet 秋季, fill B2 with 林青, B3 with “00015”",
        "在秋季工作表，B2填入林青，B3填入「00015」",
    ] {
        let result = resolve(text, &Context::default(), Scope::Auto);
        assert_eq!(
            json!(result.parsed.commands),
            json!([{"kind":"fill","sheet":true,
            "worksheet":"秋季","fields":[{"label":"B2","text":"林青"},{"label":"B3","text":"00015"}]}]),
            "{text}"
        );
    }

    for text in [
        "On sheet People, fill the email field with Jo",
        "在工作表「秋季」中，B2填入林青，姓名填入尹禾",
        "在工作表「秋季」中，B2填入林青，然后发邮件",
        "按编号把名单.xlsx的「名单」填入表格.xlsx的「秋季」然后发出去",
        "按ID把../名单.csv填入表格.xlsx",
        "在工作表「秋季」，B2填入王燕，C0填入5",
    ] {
        let result = resolve(text, &Context::default(), Scope::Auto);
        assert!(
            !result
                .parsed
                .commands
                .iter()
                .any(|c| matches!(c, Command::Fill { .. } | Command::MergeSheet { .. })),
            "{text}"
        );
    }
}

fn with_tables(prompt: &str, tables: &[&str]) -> fuyafastpath::Turn {
    resolve(
        prompt,
        &Context {
            has_attachments: true,
            tables: tables.iter().map(|s| s.to_string()).collect(),
            ..Default::default()
        },
        Scope::Auto,
    )
}

#[test]
fn attached_stems_and_roles_keep_the_actual_direction_key_and_spelling() {
    for (text, from, to, key, verify) in [
        (
            "请按「编号」把供应商里的信息补齐到本期的报价单，已有的币种请保留。",
            "供应商.xlsx",
            "一月报价单.xlsx",
            "编号",
            true,
        ),
        (
            "按照学号将新生名单补充到登记表，保留已有内容。",
            "新生名单.xlsx",
            "登记表.xlsx",
            "学号",
            false,
        ),
        (
            "把清单按序号填到总表里",
            "清单.tsv",
            "总表.xlsx",
            "序号",
            false,
        ),
        (
            "把「总 名单」中的信息按照“课程 ID”补到新表",
            "总 名单.csv",
            "新表.xlsx",
            "课程 ID",
            false,
        ),
        (
            "Fill the schedule from morning roster by Staff No.",
            "Morning Roster.csv",
            "Schedule.xlsx",
            "Staff No",
            false,
        ),
        (
            "The attendance form is checkin.xlsx. Match students from spring.csv by Student ID. Keep existing cells.",
            "Spring.csv",
            "Checkin.xlsx",
            "Student ID",
            false,
        ),
        (
            "The template is Report.xlsx. Match rows from List.tsv by Email.",
            "List.tsv",
            "Report.xlsx",
            "Email",
            false,
        ),
    ] {
        let t = with_tables(text, &["Other.csv", to, from]);
        assert_eq!(t.scope, Scope::Auto, "{text}");
        let mut action = json!({"kind":"mergeSheet","source":from,"template":to,"key":key});
        if verify {
            action["verifyTemplate"] = json!(true);
        }
        assert_eq!(json!(t.parsed.commands), json!([action]), "{text}");
        assert!(t.parsed.unresolved.is_empty());
    }
}

#[test]
fn missing_key_asks_locally_and_never_picks_a_column_by_position() {
    for (text, from, to) in [
        (
            "请根据名单把登记表补全。两份表里没有说用哪一列对齐。",
            "名单.csv",
            "登记表.xlsx",
        ),
        ("用报名表补齐总表", "报名表.tsv", "总表.xlsx"),
        ("把通讯录里的数据填入模板", "通讯录.xlsx", "模板.xlsx"),
        (
            "Fill the template from Contacts, keep existing values.",
            "Contacts.csv",
            "Template.xlsx",
        ),
        (
            "Match rows from July into Summary.",
            "July.xlsx",
            "Summary.xlsx",
        ),
    ] {
        let t = with_tables(text, &[from, to]);
        assert_eq!(
            json!(t.parsed.commands),
            json!([{"kind":"mergeSheet","source":from,"template":to}]),
            "{text}"
        );
    }
}

#[test]
fn cannot_make_new_sheet_edits_from_an_ambiguous_stem_filter_or_question() {
    for (text, tables) in [
        ("用甲补齐乙", vec!["甲.xlsx", "甲.tsv", "乙.xlsx"]),
        (
            "按id把清单填到总表",
            vec!["清单.csv", "清单.CSV", "总表.xlsx"],
        ),
        (
            "按ID把清单补齐到秋季名册",
            vec!["清单.csv", "春季名册.xlsx"],
        ),
        (
            "请按编号把清单补齐到本期的名册",
            vec!["清单.csv", "秋季名册.xlsx", "春季名册.xlsx"],
        ),
        (
            "按编号把清单补齐到名册，已有的删除请保留",
            vec!["清单.csv", "名册.xlsx"],
        ),
        (
            "按姓名把清单补齐到名册，已有的工号也覆盖",
            vec!["清单.csv", "名册.xlsx"],
        ),
        (
            "根据清单把名册补齐，先不要操作",
            vec!["清单.csv", "名册.xlsx"],
        ),
        (
            "按ID把清单填到名册，然后发出去",
            vec!["清单.csv", "名册.xlsx"],
        ),
        (
            "把清单填到总表，只处理到场的人",
            vec!["清单.csv", "总表.xlsx"],
        ),
        (
            "Don't fill Summary from July by ID.",
            vec!["July.tsv", "Summary.xlsx"],
        ),
        (
            "Fill Summary from July by ID and post it.",
            vec!["July.tsv", "Summary.xlsx"],
        ),
        (
            "Fill Report from July by ID for active employees only.",
            vec!["July.tsv", "Report.xlsx"],
        ),
        (
            "Check if you can fill Summary from July by ID.",
            vec!["July.tsv", "Summary.xlsx"],
        ),
        (
            "Fill Summary from ../July by ID",
            vec!["July.tsv", "Summary.xlsx"],
        ),
        (
            "Fill Summary from June by ID",
            vec!["July.tsv", "Summary.xlsx"],
        ),
        (
            "Fill Summary from Summary by ID",
            vec!["July.tsv", "Summary.xlsx"],
        ),
        (
            "Fill Summary from July by ID?",
            vec!["July.tsv", "Summary.xlsx"],
        ),
        (
            "Fill Summary from July by ID. Wait for my approval.",
            vec!["July.tsv", "Summary.xlsx"],
        ),
        (
            "The form is Report.xlsx. Match students from July by ID. Also submit.",
            vec!["July.tsv", "Report.xlsx"],
        ),
    ] {
        let t = with_tables(text, &tables);
        assert!(
            !t.parsed
                .commands
                .iter()
                .any(|c| matches!(c, Command::MergeSheet { .. } | Command::Fill { .. })),
            "{text} {t:?}"
        );
    }
}
