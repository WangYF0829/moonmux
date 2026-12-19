// vorbis_stream.mbt
//
// 高层解码编排：把 OGG 页流解析成 Vorbis 头并解码音频，产出 PCM。
// 对上层（CLI / WASM demo）暴露一个与 bit/floor/residue 无关的简洁接口。

///|
/// 从 OGG 页流解码 Vorbis 音频的状态机。
/// 依次消费 identification / comment / setup 三个 header packet，之后的 packet 视为音频帧。
/// 内部状态一律私有：`push_page` 逐步推进的状态机有先后依赖（header 未就绪就读不了
/// PCM），字段放开写会让外部绕过这个次序。读取统一走下面的访问器。
pub struct VorbisStream {
  priv assembler : PacketAssembler
  priv mut header_state : Int32
  priv mut info : VorbisInfo?
  priv mut comment : VorbisComment?
  // setup 不在流上留存：解析完即交给 Decoder，此后不再需要。
  priv mut decoder : Decoder?
  priv pcm : Array[Array[Float]]
  // 已见到的最大 granule position，即流中合法的 PCM 帧总数。-1 表示未见到。
  priv mut last_granule : Int64
}

///|
/// 新建空流，初始等待 identification header。
pub fn VorbisStream::new() -> VorbisStream {
  {
    assembler: PacketAssembler::new(),
    header_state: 0,
    info: None,
    comment: None,
    decoder: None,
    pcm: [],
    last_granule: -1L,
  }
}

///|
/// 喂入一个 OGG 页，按当前状态解析 header 或解码音频 packet。
///
/// 本地补丁（moonmux vendor，见 vendor/README.md）：granule 只在真正解出
/// 音频包的页上推进；出现回退的 granule 直接报错。截断/缺包的检查在
/// `trim_to_granule` 中完成。
pub fn VorbisStream::push_page(
  self : VorbisStream,
  page : OggPage,
) -> Result[Unit, String] {
  let packets = self.assembler.push_page(page)
  let mut decoded_audio = false
  for packet in packets {
    match self.header_state {
      0 =>
        match VorbisInfo::parse(packet) {
          Ok(i) => {
            self.info = Some(i)
            self.header_state = 1
          }
          Err(e) => return Err(e)
        }
      1 =>
        match VorbisComment::parse(packet) {
          Ok(c) => {
            self.comment = Some(c)
            self.header_state = 2
          }
          Err(e) => return Err(e)
        }
      2 =>
        match self.info {
          Some(i) =>
            match VorbisSetup::parse(packet, i.channels) {
              Ok(s) => {
                self.decoder = Some(Decoder::new(i, s))
                self.header_state = 3
              }
              Err(e) => return Err(e)
            }
          None => return Err("setup header before identification")
        }
      _ =>
        match self.decoder {
          Some(d) =>
            match d.decode_packet(BitReader::new(packet)) {
              Ok(out) => {
                for ch in 0..<out.length() {
                  if self.pcm.length() <= ch {
                    self.pcm.push([])
                  }
                  for s in out[ch] {
                    self.pcm[ch].push(s)
                  }
                }
                decoded_audio = true
              }
              Err(e) => return Err(e)
            }
          None => return Err("audio packet before setup")
        }
    }
  }
  // granule position 记录该页结束时流中的合法 PCM 帧总数；-1 表示该页没有
  // 结束任何 audio packet。header 页的 granule 不参与（应为 0）。
  if decoded_audio && page.granule_position >= 0L {
    if self.last_granule >= 0L && page.granule_position < self.last_granule {
      return Err(
        "non-monotonic granule position: page granule " +
        page.granule_position.to_string() +
        " is before previous " +
        self.last_granule.to_string(),
      )
    }
    self.last_granule = page.granule_position
  }
  Ok(())
}

///|
/// 三个 header 是否已全部解析完成。
pub fn VorbisStream::is_ready(self : VorbisStream) -> Bool {
  self.header_state >= 3
}

///|
/// comment 头里的元数据（TITLE / ARTIST 等）；comment 头尚未解析时为 `None`。
///
/// 播放器可在 `is_ready()` 为真后读它来显示曲目信息。
/// `decode_ogg` 返回的流一定已解析过 comment 头，除非文件在该头之前就结束了。
pub fn VorbisStream::metadata(self : VorbisStream) -> VorbisComment? {
  self.comment
}

///|
/// 采样率（header 解析完成后可用，否则返回 0）。
pub fn VorbisStream::sample_rate(self : VorbisStream) -> Int32 {
  match self.info {
    Some(i) => i.sample_rate
    None => 0
  }
}

///|
/// 声道数。
pub fn VorbisStream::channels(self : VorbisStream) -> Int32 {
  match self.info {
    Some(i) => i.channels
    None => 0
  }
}

///|
/// 累计解码出的 PCM 样本（每声道一个 Float 数组，约 [-1,1]）。
pub fn VorbisStream::pcm(self : VorbisStream) -> Array[Array[Float]] {
  self.pcm
}

///|
/// 已见到的最大 granule position，即合法的 PCM 帧总数；尚未见到时返回 -1。
pub fn VorbisStream::granule_position(self : VorbisStream) -> Int64 {
  self.last_granule
}

///|
/// 把 PCM 裁剪到 granule position 指定的长度。
///
/// Vorbis 按块编码，最后一个 packet 往往解出超过原始长度的样本（编码器补的
/// 尾巴）。granule position 才是权威的帧数，多出来的部分必须丢掉。
/// 增量喂页的调用方应在流结束后自行调用一次；`decode_ogg` 已经代为调用。
///
/// 本地补丁（moonmux vendor）：
///   * 各声道长度不一致时报错；
///   * granule 可以比实际解码出的 PCM 多出有限长度的合法编码器尾部 padding
///     （实测 ffmpeg/libvorbis 的 3.794 s 文件：granule 167315，解码 166400 帧，
///     ffmpeg 自己也输出 166400 帧）。允许最多 Vorbis 最大块大小（8192）帧的
///     超出并裁到实际解码长度，与 ffmpeg 的行为一致；
///   * 超出 8192 帧的 granule（如 92100 对 44608、2^40）仍拒绝，避免异常流把
///     info 的时长显示成与实际输出严重不符。
pub fn VorbisStream::trim_to_granule(
  self : VorbisStream,
) -> Result[Unit, String] {
  let mut decoded = 0
  for ch in 0..<self.pcm.length() {
    // 先和当前长度比较再转换，避免 granule 超出 Int 范围时转换溢出
    let cur = self.pcm[ch].length()
    if cur > decoded {
      decoded = cur
    }
  }
  for ch in 0..<self.pcm.length() {
    if self.pcm[ch].length() != decoded {
      return Err(
        "Vorbis channels decoded to different sample counts (" +
        self.pcm[ch].length().to_string() +
        " vs " +
        decoded.to_string() +
        ")",
      )
    }
  }
  if self.last_granule < 0L {
    if decoded > 0 {
      return Err("Vorbis stream has decoded audio but no granule position")
    }
    return Ok(())
  }
  let granule = self.last_granule
  let decoded64 = decoded.to_int64()
  // Vorbis I allows an encoder end-padding overshoot of up to one block;
  // 8192 is the largest block size the format permits.
  let allowed64 = decoded64 + 8192L
  if granule > allowed64 {
    return Err(
      "Vorbis granule position " +
      granule.to_string() +
      " exceeds decoded sample count " +
      decoded.to_string() +
      " by more than the allowed end-padding bound (8192 frames)",
    )
  }
  let limit = if granule > decoded64 { decoded } else { granule.to_int() }
  for ch in 0..<self.pcm.length() {
    let cur = self.pcm[ch].length()
    if limit < cur {
      let trimmed : Array[Float] = []
      for i in 0..<limit {
        trimmed.push(self.pcm[ch][i])
      }
      self.pcm[ch] = trimmed
    }
  }
  Ok(())
}

///|
/// 一次性解码整个 OGG 文件字节，返回流（含 PCM 与头信息）。便捷封装。
///
/// 本地补丁（moonmux vendor）：只接受单条非链式逻辑流（首个 BOS 之后的页
/// 不得再带 BOS，serial 必须一致），并要求最后一个 packet 完整结束。
pub fn decode_ogg(data : Bytes) -> Result[VorbisStream, String] {
  let stream = VorbisStream::new()
  let mut offset = 0
  let mut serial = 0U
  let mut first = true
  while offset < data.length() {
    match OggPage::parse(data, offset) {
      Ok(page) => {
        if first {
          if (page.header_type & FLAG_BOS) == 0 {
            return Err("first Vorbis page must have BOS flag")
          }
          serial = page.serial_number
          first = false
        } else {
          if (page.header_type & FLAG_BOS) != 0 {
            return Err("chained Ogg Vorbis streams are not supported")
          }
          if page.serial_number != serial {
            return Err("multiplexed Ogg Vorbis streams are not supported")
          }
        }
        match stream.push_page(page) {
          Ok(_) => ()
          Err(e) => return Err(e)
        }
        offset += page.total_size()
      }
      Err(e) => return Err(e)
    }
  }
  if stream.assembler.has_partial() {
    return Err("Ogg Vorbis stream ends with an unfinished packet")
  }
  match stream.trim_to_granule() {
    Ok(_) => Ok(stream)
    Err(e) => Err(e)
  }
}
