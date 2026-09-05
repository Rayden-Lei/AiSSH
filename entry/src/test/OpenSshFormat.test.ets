// OpenSshFormat 编解码层本地单测（架构文档 §9 测试表 M6 行）。
// t5（M6-5）交付。已知答案向量来自真实 ssh-keygen 生成的密钥（ed25519 + RSA-3072）：
// 公钥行与指纹由 ssh-keygen -lf 产出，SPKI DER 由该密钥参数按 RFC 8410/5280 构造并经
// openssl pkey -pubin 独立回验。断言口径：从 SPKI 输入逐字节复现 ssh-keygen 公钥行
// ——宿主机 node 以同一 .ets 源码跑过全部断言（含 SHA256 指纹 == ssh-keygen -lf），
// 本套件在设备/宿主 hypium 上复跑同样的编解码断言（指纹摘要计算在 KeyStore，
// 由设备端 cryptoFramework 完成，此处用 wire blob 的 base64 全等间接锁定）。
// 验证顺序约定（t5）：python/ssh-keygen 交叉验证 → node 已知答案断言 → 本套件。

import { describe, it, expect } from '@ohos/hypium';
import {
  asciiBytes, concatBytes, sshString, toMpi, base64Encode, base64EncodeNoPad,
  base64Decode, parseRsaSpki, ed25519RawFromSpki, buildEd25519Blob, buildRsaBlob,
  openSshLine, checkOpenSshLine
} from '../main/ets/storage/OpenSshFormat';
import { AppError } from '../main/ets/core/errors/AppError';
import { ErrorCode } from '../main/ets/core/errors/ErrorCode';

// ---- 已知答案向量（真实 ssh-keygen 密钥，勿改动）----

// ed25519 SPKI DER（44 字节 = RFC 8410 固定 12 字节前缀 + 32 字节裸公钥）。
const ED_SPKI_HEX = '302a300506032b657003210063ef039e928c1c1abf294d9d4850d1af14a10220c20c90a6144ea361c77fd66c';
// ssh-keygen 公钥行（comment: aissh-t5-ed@test）。
const ED_LINE = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGPvA56SjBwavylNnUhQ0a8UoQIgwgyQphROo2HHf9Zs aissh-t5-ed@test';
// ssh-keygen -lf 指纹（SHA256: 后的 base64 无 padding 段）。
const ED_FINGERPRINT = 'pM1z47g2YpVnA7riDUpASD9pOAG1n6Z/aPBLc1sXaOs';

// rsa-3072 SPKI DER（422 字节）。
const RSA_SPKI_B64 = 'MIIBojANBgkqhkiG9w0BAQEFAAOCAY8AMIIBigKCAYEAwoTAog2MARl35qJweCpTu1sfLWM5XskqrdD3xkglPqPhNf4AySuIFC3d63S+NMHASppQkJvxb3z7AFL+mLQwfq3tI2XIHcb13ptO6gjVSy/SKBkJHyFlVCNggjPVe53vdzIK+/bW9oVJG2CjS+MPZr/gSraneuaMaVd8tF1NBn7qykI2LTNohEhkeidr6WNMjkWWeBcckQCeT1WVEO76U0B3SJfJkj+g25KCtZR8KDs5qV3bJIQ6c2Y7oEcnnJ4z+9seKbEC+a5B8Joub3N+KFOAxd3/HMCT/uALlztpeou049apz6dyce61W7lM7DvOvSvnQeDo11/BCUYYJsnxjrRQ0z2KQk1zqqjQsfP3UCTw/6ahQjH1uqezRPNIjQ4sqk/vwtIC0vMlHiN/1hZ93Qm9ZrmHM7Zx7c1DzaKvxNiOnxNf25oS1sHhfbweCUvrf8b6JsBA30vvxm7rEH7L+u/cvYPX/y9oJcEHGfbAKCLqWzubcOlDDKR1aBiwx0o7AgMBAAE=';
const RSA_LINE = 'ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQDChMCiDYwBGXfmonB4KlO7Wx8tYzleySqt0PfGSCU+o+E1/gDJK4gULd3rdL40wcBKmlCQm/FvfPsAUv6YtDB+re0jZcgdxvXem07qCNVLL9IoGQkfIWVUI2CCM9V7ne93Mgr79tb2hUkbYKNL4w9mv+BKtqd65oxpV3y0XU0GfurKQjYtM2iESGR6J2vpY0yORZZ4FxyRAJ5PVZUQ7vpTQHdIl8mSP6DbkoK1lHwoOzmpXdskhDpzZjugRyecnjP72x4psQL5rkHwmi5vc34oU4DF3f8cwJP+4AuXO2l6i7Tj1qnPp3Jx7rVbuUzsO869K+dB4OjXX8EJRhgmyfGOtFDTPYpCTXOqqNCx8/dQJPD/pqFCMfW6p7NE80iNDiyqT+/C0gLS8yUeI3/WFn3dCb1muYcztnHtzUPNoq/E2I6fE1/bmhLWweF9vB4JS+t/xvomwEDfS+/GbusQfsv679y9g9f/L2glwQcZ9sAoIupbO5tw6UMMpHVoGLDHSjs= aissh-t5-rsa@test';
const RSA_FINGERPRINT = 'RmF8e1ValAwBH+ObfEAQZIU9/XobDGZGQSlMLvU7PFk';

function hexToBytes(hex: string): Uint8Array {
  const out = new Uint8Array(hex.length / 2);
  for (let i = 0; i < out.length; i++) {
    out[i] = parseInt(hex.substring(i * 2, i * 2 + 2), 16);
  }
  return out;
}

function bytesEqual(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) {
    return false;
  }
  for (let i = 0; i < a.length; i++) {
    if (a[i] !== b[i]) {
      return false;
    }
  }
  return true;
}

export default function openSshFormatTest() {
  describe('OpenSshFormatTest', () => {

    // ---- ① 已知答案：SPKI → wire blob → authorized_keys 行 ----
    it('kat_ed25519_spki_to_line', 0, () => {
      const raw = ed25519RawFromSpki(hexToBytes(ED_SPKI_HEX));
      expect(raw.length).assertEqual(32);
      const blob = buildEd25519Blob(raw);
      const line = openSshLine('ssh-ed25519', blob, 'aissh-t5-ed@test');
      expect(line).assertEqual(ED_LINE);
      // wire blob 的 base64 段全等（锁定 blob 本身，等价锁定 SHA256 指纹）
      const seg = ED_LINE.split(' ')[1];
      expect(base64Encode(blob)).assertEqual(seg);
    });

    it('kat_ed25519_fingerprint_vector_shape', 0, () => {
      // 指纹向量占位校验：确保向量非空且不含 padding（base64 装配层的输出契约）。
      expect(ED_FINGERPRINT.length).assertEqual(43);
      expect(RSA_FINGERPRINT.length).assertEqual(43);
      expect(ED_FINGERPRINT.indexOf('=')).assertEqual(-1);
      expect(RSA_FINGERPRINT.indexOf('=')).assertEqual(-1);
    });

    it('kat_rsa3072_spki_to_line', 0, () => {
      const der = base64Decode(RSA_SPKI_B64);
      expect(der === null).assertFalse();
      if (der === null) {
        return;
      }
      expect(der.length).assertEqual(422);
      const key = parseRsaSpki(der);
      expect(key.e.length).assertEqual(3);   // e = 010001
      expect(key.n.length).assertEqual(385); // 3072-bit 模数带符号 0x00 头
      expect(key.e[2]).assertEqual(0x01);
      const blob = buildRsaBlob(key);
      const line = openSshLine('ssh-rsa', blob, 'aissh-t5-rsa@test');
      expect(line).assertEqual(RSA_LINE);
      expect(base64Encode(blob)).assertEqual(RSA_LINE.split(' ')[1]);
    });

    it('kat_lines_pass_native_contract_check', 0, () => {
      // 重建行必须满足 C++ DecodeOpenSshPublicKey 的全部约束（SshSession.cpp 镜像）。
      expect(checkOpenSshLine(ED_LINE)).assertTrue();
      expect(checkOpenSshLine(RSA_LINE)).assertTrue();
    });

    // ---- ② mpint / sshString / base64 单元 ----
    it('mpint_leading_zero_and_sign_byte', 0, () => {
      expect(bytesEqual(toMpi(new Uint8Array([0x00, 0xc0, 0x01])), new Uint8Array([0x00, 0xc0, 0x01])))
        .assertTrue();   // 保留必要的 0x00 符号头
      expect(bytesEqual(toMpi(new Uint8Array([0x00, 0x00, 0x7f])), new Uint8Array([0x7f])))
        .assertTrue();   // 剥多余的 0x00
      expect(bytesEqual(toMpi(new Uint8Array([0xff, 0x01])), new Uint8Array([0x00, 0xff, 0x01])))
        .assertTrue();   // 高位为 1 补 0x00
      expect(toMpi(new Uint8Array([0x00, 0x00])).length).assertEqual(0); // 零值 → 空串
      expect(bytesEqual(toMpi(new Uint8Array([0x01, 0x00, 0x01])), new Uint8Array([0x01, 0x00, 0x01])))
        .assertTrue();   // e=65537 原样
    });

    it('sshString_length_prefix_big_endian', 0, () => {
      const s = sshString(asciiBytes('ssh-rsa'));
      expect(s.length).assertEqual(11);
      expect(s[0]).assertEqual(0);
      expect(s[3]).assertEqual(7);
      expect(s[4]).assertEqual(115); // 's'
      expect(s[10]).assertEqual(97); // 'a'
    });

    it('base64_roundtrip_and_noPad', 0, () => {
      const bytes = new Uint8Array([0, 1, 2, 250, 251, 252, 253, 254, 255]);
      const enc = base64Encode(bytes);
      const dec = base64Decode(enc);
      expect(dec === null).assertFalse();
      if (dec !== null) {
        expect(bytesEqual(bytes, dec)).assertTrue();
      }
      // 1/2/3 字节尾组的 padding 形态
      expect(base64Encode(new Uint8Array([0]))).assertEqual('AA==');
      expect(base64Encode(new Uint8Array([0, 0]))).assertEqual('AAA=');
      expect(base64Encode(new Uint8Array([0, 0, 0]))).assertEqual('AAAA');
      expect(base64EncodeNoPad(new Uint8Array([0]))).assertEqual('AA');
    });

    it('base64_decode_rejects_malformed', 0, () => {
      expect(base64Decode('')).assertNull();          // 空串
      expect(base64Decode('abc')).assertNull();       // 长度非 4 倍数
      expect(base64Decode('ab_c')).assertNull();      // 非法字符
      expect(base64Decode('A=AA')).assertNull();      // padding 不在末组
      expect(base64Decode('AA=A')).assertNull();      // padding 后有数据
      expect(base64Decode('AAAA') !== null).assertTrue(); // 合法最短输入
    });

    // ---- ③ SPKI 解析负向 ----
    it('ed25519_spki_rejects_bad_shape', 0, () => {
      let thrown = '';
      try {
        ed25519RawFromSpki(new Uint8Array(40)); // 非 44 也非 32
      } catch (e) {
        thrown = e instanceof AppError ? e.code : '';
      }
      expect(thrown).assertEqual(ErrorCode.STORE_HUKS_EXPORT);
    });

    it('ed25519_raw32_defensive_path', 0, () => {
      // 防御兼容：32 字节裸钥直接返回（官方文档密钥导入格式的描述形态）。
      const raw = new Uint8Array(32);
      for (let i = 0; i < 32; i++) {
        raw[i] = i;
      }
      expect(bytesEqual(ed25519RawFromSpki(raw), raw)).assertTrue();
    });

    it('rsa_spki_rejects_tampered_oid', 0, () => {
      const der = base64Decode(RSA_SPKI_B64);
      expect(der === null).assertFalse();
      if (der === null) {
        return;
      }
      const bad = der.slice();
      bad[10] = 0x00; // 破坏 rsaEncryption OID 区
      let thrown = '';
      try {
        parseRsaSpki(bad);
      } catch (e) {
        thrown = e instanceof AppError ? e.code : '';
      }
      expect(thrown).assertEqual(ErrorCode.STORE_HUKS_EXPORT);
    });

    it('rsa_spki_rejects_truncated', 0, () => {
      let thrown = '';
      try {
        parseRsaSpki(new Uint8Array([0x30, 0x10, 0x02, 0x01]));
      } catch (e) {
        thrown = e instanceof AppError ? e.code : '';
      }
      expect(thrown).assertEqual(ErrorCode.STORE_HUKS_EXPORT);
    });

    // ---- ④ checkOpenSshLine 负向（C++ 契约防御）----
    it('checkLine_rejects_mangled_lines', 0, () => {
      expect(checkOpenSshLine('')).assertFalse();                          // 空行
      expect(checkOpenSshLine('ssh-ed25519')).assertFalse();               // 缺 base64
      expect(checkOpenSshLine('ssh-ed25519 AAAA')).assertFalse();          // blob 过短
      expect(checkOpenSshLine('ssh-dss AAAA')).assertFalse();              // 类型与 blob 头不一致
      expect(checkOpenSshLine('ssh-ed25519 ****')).assertFalse();          // 非法 base64
      expect(checkOpenSshLine('  ' + ED_LINE)).assertTrue();               // 允许前导空白（C++ 同语义）
    });

    it('openSshLine_omits_empty_comment', 0, () => {
      const blob = buildEd25519Blob(ed25519RawFromSpki(hexToBytes(ED_SPKI_HEX)));
      const noComment = openSshLine('ssh-ed25519', blob, '');
      expect(noComment).assertEqual('ssh-ed25519 ' + ED_LINE.split(' ')[1]);
    });

    // ---- ⑤ 拼接工具回归 ----
    it('concatBytes_and_hexToBytes_helper', 0, () => {
      const joined = concatBytes([asciiBytes('ab'), new Uint8Array([0x00]), asciiBytes('cd')]);
      expect(joined.length).assertEqual(5);
      expect(joined[2]).assertEqual(0);
      expect(hexToBytes('302a').length).assertEqual(2);
      expect(hexToBytes('302a')[1]).assertEqual(0x2a);
    });
  });
}
