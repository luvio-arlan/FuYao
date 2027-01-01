//! 流式解码。网络分块可以切在任何字节上，包括一个汉字的中间，所以攒够整行才解码。

#[derive(Debug, Clone, Default)]
pub struct Sse {
    line: Vec<u8>,
    data: String,
}

impl Sse {
    /// 送入一段字节，返回其中已经完整的消息体。
    pub fn push(&mut self, bytes: &[u8]) -> Vec<String> {
        let mut out = Vec::new();
        for part in bytes.split_inclusive(|b| *b == b'\n') {
            self.line.extend_from_slice(part);
            if part.ends_with(b"\n") {
                let line = std::mem::take(&mut self.line);
                self.take(&String::from_utf8_lossy(&line), &mut out);
            }
        }
        out
    }

    /// 连接结束。有的服务端最后一条不带空行，也要交出来。
    pub fn end(&mut self) -> Vec<String> {
        let mut out = Vec::new();
        let line = std::mem::take(&mut self.line);
        self.take(&String::from_utf8_lossy(&line), &mut out);
        self.take("", &mut out);
        out
    }

    fn take(&mut self, line: &str, out: &mut Vec<String>) {
        let line = line.trim_end_matches(['\n', '\r']);
        if line.is_empty() {
            let d = std::mem::take(&mut self.data);
            if !d.is_empty() && d != "[DONE]" {
                out.push(d);
            }
        } else if let Some(d) = line.strip_prefix("data:") {
            if !self.data.is_empty() {
                self.data.push('\n');
            }
            self.data.push_str(d.strip_prefix(' ').unwrap_or(d));
        }
    }
}
