//! 边收边拆：模型还在写 `{"steps":[{…},{…` 时，写完一步就交出一步，不等整段结束。
//! 每个字节只看一次。

use serde_json::Value;

#[derive(Debug, Clone, Default)]
pub struct StepStream {
    buf: String,
    pos: usize,
    depth: u32,
    quoted: bool,
    escaped: bool,
    /// 最近读完的一个字符串在 `buf` 里的范围，用来认出键名。
    word: (usize, usize),
    inside: bool,
    start: Option<usize>,
}

impl StepStream {
    pub fn push(&mut self, delta: &str) -> Vec<Value> {
        self.buf.push_str(delta);
        let mut out = Vec::new();
        while let Some(&b) = self.buf.as_bytes().get(self.pos) {
            let at = self.pos;
            self.pos += 1;
            if self.quoted {
                match b {
                    _ if self.escaped => self.escaped = false,
                    b'\\' => self.escaped = true,
                    b'"' => {
                        self.quoted = false;
                        self.word.1 = at;
                    }
                    _ => {}
                }
                continue;
            }
            match b {
                b'"' => {
                    self.quoted = true;
                    self.word = (at + 1, at + 1);
                }
                b'[' | b'{' => {
                    if b == b'[' && self.depth == 1 {
                        self.inside = self.buf.get(self.word.0..self.word.1) == Some("steps");
                    }
                    if b == b'{' && self.inside && self.depth == 2 {
                        self.start = Some(at);
                    }
                    self.depth += 1;
                }
                b']' | b'}' => {
                    self.depth = self.depth.saturating_sub(1);
                    if self.inside && self.depth == 2 {
                        let piece = self.start.take().and_then(|s| self.buf.get(s..=at));
                        out.extend(piece.and_then(|p| serde_json::from_str(p).ok()));
                    }
                    if self.depth == 1 {
                        self.inside = false;
                    }
                }
                _ => {}
            }
        }
        out
    }

    /// 到目前为止收到的全部原文。
    pub fn raw(&self) -> &str {
        &self.buf
    }
}
