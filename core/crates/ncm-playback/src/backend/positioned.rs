//! Apple：RemoteIO 在中断中可能完全不拉样本。因此不能从控制线程等
//! Player::clear/try_seek，也不能让实时线程等解码线程的 seek 回执。
use super::*;
use std::io::{self, BufReader, Read, SeekFrom};
use std::os::unix::fs::FileExt;

// 每次预定位有独立游标；try_clone 的 fd 共享文件偏移，不能与旧解码器交叉 seek。
// 固定最初打开的 inode，避免缓存被淘汰或替换后跳到另一份文件。
struct Cursor {
    file: Arc<File>,
    offset: u64,
}

impl Read for Cursor {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        let n = self.file.read_at(buf, self.offset)?;
        self.offset += n as u64;
        Ok(n)
    }
}

impl Seek for Cursor {
    fn seek(&mut self, pos: SeekFrom) -> io::Result<u64> {
        self.offset = match pos {
            SeekFrom::Start(offset) => Some(offset),
            SeekFrom::Current(delta) => self.offset.checked_add_signed(delta),
            SeekFrom::End(delta) => self.file.metadata()?.len().checked_add_signed(delta),
        }
        .ok_or(io::ErrorKind::InvalidInput)?;
        Ok(self.offset)
    }
}

pub(super) fn prepare(file: Arc<File>, target: Duration) -> Result<ThreadedSource, PlaybackError> {
    let len = file.metadata()?.len();
    let mut decoder = Decoder::builder()
        .with_data(BufReader::new(Cursor { file, offset: 0 }))
        .with_byte_len(len)
        .with_seekable(true)
        .build()
        .map_err(|e| PlaybackError::Decode(e.to_string()))?;
    decoder
        .try_seek(target)
        .map_err(|e| PlaybackError::Unsupported(e.to_string()))?;
    ThreadedSource::seekable(decoder)
        .map_err(|e| PlaybackError::NoBackend(format!("ncm-decode: {e}")))
}
