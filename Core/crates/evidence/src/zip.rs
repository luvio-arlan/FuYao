//! 只存储、不压缩的最小 ZIP。时间戳固定，相同输入得到相同字节，便于按哈希核验落盘结果。

fn crc32(data: &[u8]) -> u32 {
    let mut crc = u32::MAX;
    for b in data {
        crc ^= u32::from(*b);
        for _ in 0..8 {
            crc = if crc & 1 == 1 {
                (crc >> 1) ^ 0xEDB8_8320
            } else {
                crc >> 1
            };
        }
    }
    !crc
}

fn le16(out: &mut Vec<u8>, v: u16) {
    out.extend_from_slice(&v.to_le_bytes());
}
fn le32(out: &mut Vec<u8>, v: u32) {
    out.extend_from_slice(&v.to_le_bytes());
}
fn len32(n: usize) -> u32 {
    u32::try_from(n).unwrap_or(u32::MAX)
}

/// 共用的本地头/中央目录字段：版本、标志、方法、时间、CRC、大小、名长、扩展长。
fn common(out: &mut Vec<u8>, name: &str, data: &[u8], crc: u32) {
    le16(out, 20);
    le16(out, 0x0800); // UTF-8 名称
    le16(out, 0);
    le16(out, 0);
    le16(out, 0x5C21); // 2026-01-01
    le32(out, crc);
    le32(out, len32(data.len()));
    le32(out, len32(data.len()));
    le16(out, u16::try_from(name.len()).unwrap_or(u16::MAX));
    le16(out, 0);
}

pub(crate) fn store(files: &[(&str, String)]) -> Vec<u8> {
    let mut out = Vec::new();
    let mut dir = Vec::new();
    for (name, body) in files {
        let data = body.as_bytes();
        let crc = crc32(data);
        let offset = len32(out.len());
        le32(&mut out, 0x0403_4B50);
        common(&mut out, name, data, crc);
        out.extend_from_slice(name.as_bytes());
        out.extend_from_slice(data);
        le32(&mut dir, 0x0201_4B50);
        le16(&mut dir, 20);
        common(&mut dir, name, data, crc);
        le16(&mut dir, 0);
        le16(&mut dir, 0);
        le16(&mut dir, 0);
        le32(&mut dir, 0);
        le32(&mut dir, offset);
        dir.extend_from_slice(name.as_bytes());
    }
    let start = len32(out.len());
    let count = u16::try_from(files.len()).unwrap_or(u16::MAX);
    out.extend_from_slice(&dir);
    le32(&mut out, 0x0605_4B50);
    le16(&mut out, 0);
    le16(&mut out, 0);
    le16(&mut out, count);
    le16(&mut out, count);
    le32(&mut out, len32(dir.len()));
    le32(&mut out, start);
    le16(&mut out, 0);
    out
}

#[cfg(test)]
mod tests {
    #[test]
    fn crc_known_vector() {
        assert_eq!(super::crc32(b"123456789"), 0xCBF4_3926);
    }
}
