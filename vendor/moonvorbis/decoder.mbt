// decoder.mbt
//
// Vorbis 解码主循环：读 mode、解 floor/residue、反耦合、IMDCT、加窗重叠，输出 PCM。

///|
/// 有状态的解码器。
pub struct Decoder {
  info : VorbisInfo
  setup : VorbisSetup
  window0 : Array[Float]
  window1 : Array[Float]
  previous_window : Array[Array[Float]]
  previous_length : Array[Int32]
}

///|
/// 构造解码器，预计算两个 block size 的 window，并按声道数分配重叠缓冲。
pub fn Decoder::new(info : VorbisInfo, setup : VorbisSetup) -> Decoder {
  let window0 = compute_window(info.blocksize0 >> 1)
  let window1 = compute_window(info.blocksize1 >> 1)
  let previous_window : Array[Array[Float]] = []
  let previous_length : Array[Int32] = []
  for _ in 0..<info.channels {
    let w : Array[Float] = []
    for _ in 0..<(info.blocksize1 >> 1) {
      w.push(0)
    }
    previous_window.push(w)
    previous_length.push(0)
  }
  { info, setup, window0, window1, previous_window, previous_length, }
}

///|
/// 解码一个音频 packet，返回每声道的 PCM 样本（首帧为空）。
pub fn Decoder::decode_packet(
  self : Decoder,
  br : BitReader,
) -> Result[Array[Array[Float]], String] {
  // 音频 packet 的第一个 bit 是 packet type（0 = audio，1 = header）
  if br.read_bits(1) != 0 {
    return Err("not an audio packet")
  }
  let mode_number = br.read_bits(ilog(self.setup.modes.length() - 1))
  // 本地补丁：模式号越界时返回错误，不越界索引 modes。
  if mode_number < 0 || mode_number >= self.setup.modes.length() {
    return Err("audio packet mode number out of range")
  }
  let mode = self.setup.modes[mode_number]
  let blockflag = mode.blockflag
  let n = if blockflag == 1 {
    self.info.blocksize1
  } else {
    self.info.blocksize0
  }
  let n2 = n >> 1
  let prev = if blockflag == 1 { br.read_bits(1) } else { 0 }
  let next = if blockflag == 1 { br.read_bits(1) } else { 0 }
  // 本地补丁：空包或截断包在读模式号/前后块标志时就已读穿 packet 末尾。
  // 必须立刻返回 Err——继续按补出的 0 位解会把短块当成前一个长块的后续，
  // 在窗口重叠阶段越界（A2 第 10 个空包 Panic 的根因）。
  if br.overrun() {
    return Err("truncated audio packet: bitstream ended in frame header")
  }

  // window 边界：长短块切换时，sin 窗口区域按小块的尺寸收窄
  let left_start = if blockflag == 1 && prev == 0 {
    (n - self.info.blocksize0) >> 2
  } else {
    0
  }
  let right_start = if blockflag == 1 && next == 0 {
    (3 * n - self.info.blocksize0) >> 2
  } else {
    n2
  }
  let right_end = if blockflag == 1 && next == 0 {
    (3 * n + self.info.blocksize0) >> 2
  } else {
    n
  }

  let mapping = self.setup.mappings[mode.mapping]
  let channels = self.info.channels

  // floor 解码：解出本声道的包络曲线，并记下它是否真的给了数据
  let floor_curves : Array[Array[Float]] = []
  let has_floor : Array[Int32] = []
  for ch in 0..<channels {
    let mux = if mapping.submaps > 1 { mapping.mux[ch] } else { 0 }
    let floor = self.setup.floors[mapping.floor[mux]]
    match floor {
      Floor::Type1(f1) => {
        // floor 1 自带一位「floor 已用」标志；未置位时本声道没有包络。
        if br.read_bits(1) == 0 {
          has_floor.push(0)
          floor_curves.push([])
          continue
        }
        let final_y = match f1.decode(br, self.setup.codebooks) {
          Ok(y) => y
          Err(e) => return Err(e)
        }
        has_floor.push(1)
        floor_curves.push(f1.synthesize(final_y, n2))
      }
      Floor::Type0(f0) => {
        // floor 0 没有独立的标志位：幅度为 0 就表示本帧没有 floor 数据。
        // 这一点要读完幅度才知道，所以只能先解再看。
        let memo = match f0.decode(br, self.setup.codebooks) {
          Ok(m) => m
          Err(e) => return Err(e)
        }
        match memo {
          Some(lsp) => {
            has_floor.push(1)
            floor_curves.push(f0.synthesize(lsp, n2))
          }
          None => {
            has_floor.push(0)
            floor_curves.push([])
          }
        }
      }
    }
  }
  // 本地补丁：floor 阶段读穿 packet 末尾时不得继续合成。
  if br.overrun() {
    return Err("truncated audio packet: bitstream ended in floor data")
  }

  // 每声道系数缓冲（长度 n，容纳 type 2 的 2*n2 个系数）
  let channel_buffers : Array[Array[Float]] = []
  for _ in 0..<channels {
    let buf : Array[Float] = []
    for _ in 0..<n {
      buf.push(0)
    }
    channel_buffers.push(buf)
  }

  // residue 解码：每个 submap 收集其声道，若全为 floor=0 则跳过
  for s in 0..<mapping.submaps {
    let mut any_floor = false
    for ch in 0..<channels {
      let mux = if mapping.submaps > 1 { mapping.mux[ch] } else { 0 }
      if mux == s && has_floor[ch] == 1 {
        any_floor = true
      }
    }
    if any_floor {
      let residue = self.setup.residues[mapping.residue[s]]
      // 把本 submap 所有声道交给 residue，floor_used=0 的声道标记为 skip
      // （对应参考实现的 do_not_decode）。非交错路径下这些声道的 classbook
      // 与 VQ 码字都不读；交错路径本来就每组只读一个 classbook，不受影响。
      let sub_targets : Array[Array[Float]] = []
      let sub_skip : Array[Int32] = []
      for ch in 0..<channels {
        let mux = if mapping.submaps > 1 { mapping.mux[ch] } else { 0 }
        if mux == s {
          sub_targets.push(channel_buffers[ch])
          // 耦合对内的声道即使 floor_used=0 也不跳过：编码器仍为它写 VQ
          sub_skip.push(
            if has_floor[ch] == 1 || mapping.coupling_steps > 0 {
              0
            } else {
              1
            },
          )
        }
      }
      match
        residue.decode(br, self.setup.codebooks, sub_targets, sub_skip, n2) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
    }
  }
  // 本地补丁：residue 阶段读穿 packet 末尾时不得继续合成。
  if br.overrun() {
    return Err("truncated audio packet: bitstream ended in residue data")
  }

  // 反耦合：从最后一对耦合逆序还原 magnitude/angle 为左右声道
  for i in 0..<mapping.coupling_steps {
    let idx = mapping.coupling_steps - 1 - i
    let m = channel_buffers[mapping.magnitude[idx]]
    let a = channel_buffers[mapping.angle[idx]]
    for j in 0..<n2 {
      let m2 = m[j]
      let a2 = a[j]
      if m2 > 0 {
        if a2 > 0 {
          m[j] = m2
          a[j] = m2 - a2
        } else {
          a[j] = m2
          m[j] = m2 + a2
        }
      } else if a2 > 0 {
        m[j] = m2
        a[j] = m2 + a2
      } else {
        a[j] = m2
        m[j] = m2 - a2
      }
    }
  }

  // floor 曲线应用：residue × floor（floor=0 的声道清零）
  for ch in 0..<channels {
    if has_floor[ch] == 1 {
      for j in 0..<n2 {
        channel_buffers[ch][j] = channel_buffers[ch][j] * floor_curves[ch][j]
      }
    } else {
      for j in 0..<n2 {
        channel_buffers[ch][j] = 0
      }
    }
  }

  // IMDCT：每声道前 n2 个频域系数原地变换为 n 个时域样本
  for ch in 0..<channels {
    inverse_mdct(channel_buffers[ch], n)
  }

  // 加窗 + 重叠相加：每声道独立
  let had_previous = if channels > 0 {
    self.previous_length[0] > 0
  } else {
    false
  }
  let out : Array[Array[Float]] = []
  for ch in 0..<channels {
    let buf = channel_buffers[ch]
    let pn = self.previous_length[ch]
    if pn > 0 {
      let w = if pn == self.info.blocksize0 >> 1 {
        self.window0
      } else {
        self.window1
      }
      for j in 0..<pn {
        buf[left_start + j] = buf[left_start + j] * w[j] +
          self.previous_window[ch][j] * w[pn - 1 - j]
      }
    }
    let prev_len = right_end - right_start
    for j in 0..<prev_len {
      self.previous_window[ch][j] = buf[right_start + j]
    }
    self.previous_length[ch] = prev_len
    if had_previous {
      let ch_out : Array[Float] = []
      for j in left_start..<right_start {
        ch_out.push(buf[j])
      }
      out.push(ch_out)
    }
  }
  // 本地补丁：音频包在解码过程中读穿 packet 末尾（BitReader 返回 0 位并
  // 置 overrun）时，不得把补出的 0 位当作有效帧输出，一律报错。
  if br.overrun() {
    return Err(
      "truncated audio packet: bitstream ended before all fields were read",
    )
  }
  if !had_previous {
    Ok([])
  } else {
    Ok(out)
  }
}
