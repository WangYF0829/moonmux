// bitreader.mbt
//
// LSB-first 位读取器（least-significant-bit first）。
//
// Vorbis 的比特流采用 LSB-first 顺序：每个字节内最低位（bit 0）最先被读取，
// 跨字节时也是低位字节先读。这与绝大多数格式（PNG、JPEG、网络协议等）使用的
// MSB-first 顺序相反，因此不能复用常见位读取实现，必须单独实现。
//
// 这是整个 OGG/Vorbis 解码器最底层的原语，codebook、floor、residue 的解码
// 全部建立在它之上。
//
// 本地补丁（moonmux vendor，见 vendor/README.md）：
//   * `read_bit` 不再用 `unsafe_get`；读取越过末尾时返回 0 并置 `overrun`
//     标志，而不是越界读或 panic。
//   * `skip` / `byte_align` 越界时同样只记录 `overrun` 并把位置钳在末尾。
//   * 上层在解析结束时检查 `overrun()`：被截断的 setup / 音频包一律报错，
//     不会把越界产生的 0 位当作有效码流静默解码。

///|
/// LSB-first 位读取器。
///
/// * `data` : 底层字节序列（只读）
/// * `pos` : 当前读取位置，单位是位，从 0 开始计数
struct BitReader {
  data : Bytes
  mut pos : Int32
  mut overrun : Bool
}

///|
/// 用给定的字节序列构造一个从第 0 位开始读取的位读取器。
pub fn BitReader::new(data : Bytes) -> BitReader {
  { data, pos: 0, overrun: false, }
}

///|
/// 返回底层字节序列的总位数（`data.length() * 8`）。
pub fn BitReader::total_bits(self : BitReader) -> Int32 {
  self.data.length() * 8
}

///|
/// 返回当前位位置。
pub fn BitReader::tell(self : BitReader) -> Int32 {
  self.pos
}

///|
/// 返回剩余可读位数。
pub fn BitReader::remaining_bits(self : BitReader) -> Int32 {
  let rem = self.total_bits() - self.pos
  if rem < 0 {
    0
  } else {
    rem
  }
}

///|
/// 是否曾在末尾之后继续读取/跳过（即码流被截断）。
pub fn BitReader::overrun(self : BitReader) -> Bool {
  self.overrun
}

///|
/// 标记码流被截断（供按剩余位数预判的调用方使用）。
pub fn BitReader::mark_overrun(self : BitReader) -> Unit {
  self.overrun = true
}

///|
/// 将读取位置移动到 `pos` 位处（用于回退或跳跃）。
pub fn BitReader::seek(self : BitReader, pos : Int32) -> Unit {
  let total = self.total_bits()
  if pos < 0 {
    self.overrun = true
    self.pos = 0
  } else if pos > total {
    self.overrun = true
    self.pos = total
  } else {
    self.pos = pos
  }
}

///|
/// 读取 1 位，返回 0 或 1（LSB-first）。
///
/// 本地补丁：到达末尾后返回 0、置 `overrun` 且不再前进；绝不越界读。
pub fn BitReader::read_bit(self : BitReader) -> Int32 {
  let total = self.total_bits()
  if self.pos < 0 || self.pos >= total {
    self.overrun = true
    return 0
  }
  let byte = self.data[self.pos >> 3].to_int()
  let shift = self.pos & 7
  self.pos += 1
  (byte >> shift) & 1
}

///|
/// 连续读取 `n` 位（LSB-first，`0 <= n <= 32`），返回无符号整数结果。
///
/// 读取到的第 1 位进入结果的 bit 0（最低位），第 2 位进入 bit 1，依此类推。
pub fn BitReader::read_bits(self : BitReader, n : Int32) -> Int32 {
  guard! n >= 0 && n <= 32
  let mut result = 0
  for i in 0..<n {
    result = result | (self.read_bit() << i)
  }
  result
}

///|
/// 跳过 `n` 位。
pub fn BitReader::skip(self : BitReader, n : Int32) -> Unit {
  guard! n >= 0
  let total = self.total_bits()
  let target = self.pos + n
  if target > total || target < self.pos {
    self.overrun = true
    self.pos = total
  } else {
    self.pos = target
  }
}

///|
/// 将读取位置对齐到下一个字节边界。
///
/// 若当前位置恰好落在字节边界上则不做任何事；否则向前跳过当前字节内
/// 剩余的位数（即 `8 - (pos mod 8)`）。
pub fn BitReader::byte_align(self : BitReader) -> Unit {
  let rem = self.pos & 7
  if rem != 0 {
    let target = self.pos + (8 - rem)
    let total = self.total_bits()
    if target > total {
      self.overrun = true
      self.pos = total
    } else {
      self.pos = target
    }
  }
}
