// vorbis_setup.mbt
//
// Vorbis setup header（第三个、也是最后一个 header）的整体解析。
//
// 把此前实现的所有配置解析器串起来：codebook、time transform、floor、
// residue、mapping、mode，并以 framing bit 收尾。

///|
/// floor 的两种类型。两者都是「给出逐样本的增益曲线」，表示方式不同。
pub enum Floor {
  Type0(Floor0)
  Type1(Floor1)
}

///|
/// 完整的 setup 配置。
pub struct VorbisSetup {
  codebooks : Array[Codebook]
  floors : Array[Floor]
  residues : Array[Residue]
  mappings : Array[Mapping]
  modes : Array[Mode]
}

///|
/// 解析 setup header packet，返回完整配置。
///
/// `channels` 是流的声道数（来自 identification header），供 mapping 解析使用。
/// 目前仅支持 floor1（floor0 返回错误）。
///
/// 本地补丁（moonmux vendor，见 vendor/README.md）：
///   * 用 `BitReader::overrun()` 检测截断：读穿 packet 末尾的 setup 一律报错，
///     不再把越界返回的 0 位当作合法字段继续解析；
///   * 校验 mode→mapping→floor/residue→codebook 等下标引用，避免畸形 setup
///     在解码音频包时越界索引 panic。
pub fn VorbisSetup::parse(
  packet : Bytes,
  channels : Int32,
) -> Result[VorbisSetup, String] {
  if packet.length() < 7 {
    return Err("truncated setup header")
  }
  // magic: \x05 "vorbis"
  if packet.unsafe_get(0) != b'\x05' ||
    packet.unsafe_get(1) != b'v' ||
    packet.unsafe_get(2) != b'o' ||
    packet.unsafe_get(3) != b'r' ||
    packet.unsafe_get(4) != b'b' ||
    packet.unsafe_get(5) != b'i' ||
    packet.unsafe_get(6) != b's' {
    return Err("not a Vorbis setup header")
  }

  let br = BitReader::new(packet)
  br.skip(7 * 8)

  // codebooks
  let codebook_count = br.read_bits(8) + 1
  let codebooks : Array[Codebook] = []
  for _ in 0..<codebook_count {
    match Codebook::parse(br) {
      Ok(cb) => codebooks.push(cb)
      Err(e) => return Err(e)
    }
  }

  // time domain transforms（仅支持全 0 类型）
  let time_count = br.read_bits(6) + 1
  for _ in 0..<time_count {
    if br.read_bits(16) != 0 {
      return Err("nonzero time domain transform")
    }
  }

  // floors
  let floor_count = br.read_bits(6) + 1
  let floors : Array[Floor] = []
  for _ in 0..<floor_count {
    let floor_type = br.read_bits(16)
    if floor_type == 0 {
      match Floor0::parse(br, codebooks) {
        Ok(f) => floors.push(Floor::Type0(f))
        Err(e) => return Err(e)
      }
    } else if floor_type == 1 {
      match Floor1::parse(br) {
        Ok(f) => floors.push(Floor::Type1(f))
        Err(e) => return Err(e)
      }
    } else {
      return Err("invalid floor type")
    }
  }

  // residues
  let residue_count = br.read_bits(6) + 1
  let residues : Array[Residue] = []
  for _ in 0..<residue_count {
    match Residue::parse(br) {
      Ok(r) => residues.push(r)
      Err(e) => return Err(e)
    }
  }

  // mappings
  let mapping_count = br.read_bits(6) + 1
  let mappings : Array[Mapping] = []
  for _ in 0..<mapping_count {
    if br.read_bits(16) != 0 {
      return Err("invalid mapping type")
    }
    match Mapping::parse(br, channels) {
      Ok(m) => mappings.push(m)
      Err(e) => return Err(e)
    }
  }

  // modes
  let modes = match parse_modes(br) {
    Ok(m) => m
    Err(e) => return Err(e)
  }

  // framing bit
  if br.read_bit() != 1 || br.overrun() {
    if br.overrun() {
      return Err("truncated setup header: bitstream overrun")
    }
    return Err("missing setup framing flag")
  }

  let n_codebooks = codebooks.length()
  let n_floors = floors.length()
  let n_residues = residues.length()
  let n_mappings = mappings.length()
  for r in residues {
    if r.classbook < 0 || r.classbook >= n_codebooks {
      return Err("residue classbook index out of range")
    }
    if codebooks[r.classbook].dimensions < 1 {
      return Err("residue classbook dimensions is zero")
    }
    for books in r.residue_books {
      for b in books {
        if b >= n_codebooks {
          return Err("residue codebook index out of range")
        }
      }
    }
  }
  for m in mappings {
    if m.submaps < 1 || m.submaps > 16 {
      return Err("mapping submaps out of range")
    }
    if m.mux.length() != 0 && m.mux.length() != channels {
      return Err("mapping mux table has wrong channel count")
    }
    if m.coupling_steps < 0 ||
      m.magnitude.length() != m.coupling_steps ||
      m.angle.length() != m.coupling_steps {
      return Err("mapping coupling table is inconsistent")
    }
    for s in 0..<m.submaps {
      if m.floor[s] < 0 || m.floor[s] >= n_floors {
        return Err("mapping floor index out of range")
      }
      if m.residue[s] < 0 || m.residue[s] >= n_residues {
        return Err("mapping residue index out of range")
      }
    }
  }
  for mode in modes {
    if mode.mapping < 0 || mode.mapping >= n_mappings {
      return Err("mode mapping index out of range")
    }
  }

  Ok({ codebooks, floors, residues, mappings, modes, })
}
