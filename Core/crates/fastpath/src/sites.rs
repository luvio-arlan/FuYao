//! 常去的网站：说得出名字就直接到，搜东西也一步到结果页，不用一层层点。

use crate::names::squash;

struct Site {
    names: &'static [&'static str],
    home: &'static str,
    /// 后面接上编码过的搜索词。
    search: &'static str,
}

const SITES: [Site; 13] = [
    Site {
        names: &["哔哩哔哩", "b站", "bilibili"],
        home: "https://www.bilibili.com",
        search: "https://search.bilibili.com/all?keyword=",
    },
    Site {
        names: &["知乎"],
        home: "https://www.zhihu.com",
        search: "https://www.zhihu.com/search?type=content&q=",
    },
    Site {
        names: &["微博"],
        home: "https://weibo.com",
        search: "https://s.weibo.com/weibo?q=",
    },
    Site {
        names: &["小红书"],
        home: "https://www.xiaohongshu.com",
        search: "https://www.xiaohongshu.com/search_result?keyword=",
    },
    Site {
        names: &["抖音"],
        home: "https://www.douyin.com",
        search: "https://www.douyin.com/search/",
    },
    Site {
        names: &["淘宝"],
        home: "https://www.taobao.com",
        search: "https://s.taobao.com/search?q=",
    },
    Site {
        names: &["京东"],
        home: "https://www.jd.com",
        search: "https://search.jd.com/Search?keyword=",
    },
    Site {
        names: &["豆瓣"],
        home: "https://www.douban.com",
        search: "https://www.douban.com/search?q=",
    },
    Site {
        names: &["youtube", "油管"],
        home: "https://www.youtube.com",
        search: "https://www.youtube.com/results?search_query=",
    },
    Site {
        names: &["github"],
        home: "https://github.com",
        search: "https://github.com/search?q=",
    },
    Site {
        names: &["百度"],
        home: "https://www.baidu.com",
        search: "https://www.baidu.com/s?wd=",
    },
    Site {
        names: &["谷歌", "google"],
        home: "https://www.google.com",
        search: "https://www.google.com/search?q=",
    },
    Site {
        names: &["必应", "bing"],
        home: "https://www.bing.com",
        search: "https://www.bing.com/search?q=",
    },
];

fn find(name: &str) -> Option<&'static Site> {
    let k = squash(name);
    let k = k
        .strip_suffix("网站")
        .or_else(|| k.strip_suffix("官网"))
        .or_else(|| k.strip_suffix("首页"))
        .unwrap_or(&k);
    SITES.iter().find(|s| s.names.contains(&k))
}

pub(crate) fn home(name: &str) -> Option<String> {
    find(name).map(|s| s.home.to_owned())
}

pub(crate) fn search(name: &str, query: &str) -> Option<String> {
    let s = find(name)?;
    let q = query.trim().bytes().fold(String::new(), |mut o, b| {
        if b.is_ascii_alphanumeric() || b"-_.~".contains(&b) {
            o.push(char::from(b));
        } else {
            o.push_str(&format!("%{b:02X}"));
        }
        o
    });
    (!q.is_empty()).then(|| format!("{}{q}", s.search))
}
