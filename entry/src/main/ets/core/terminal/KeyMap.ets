// Keystroke → byte sequence encoder for VT/xterm.
// All functions return a freshly-allocated Uint8Array.

function bytes(s: string): Uint8Array {
  const out = new Uint8Array(s.length);
  for (let i = 0; i < s.length; i++) out[i] = s.charCodeAt(i) & 0xFF;
  return out;
}

export function utf8Encode(text: string): Uint8Array {
  const enc: number[] = [];
  for (let i = 0; i < text.length; i++) {
    let cp = text.charCodeAt(i);
    if (cp >= 0xD800 && cp <= 0xDBFF && i + 1 < text.length) {
      const low = text.charCodeAt(i + 1);
      if (low >= 0xDC00 && low <= 0xDFFF) {
        cp = 0x10000 + ((cp - 0xD800) << 10) + (low - 0xDC00);
        i++;
      }
    }
    if (cp < 0x80) {
      enc.push(cp);
    } else if (cp < 0x800) {
      enc.push(0xC0 | (cp >> 6));
      enc.push(0x80 | (cp & 0x3F));
    } else if (cp < 0x10000) {
      enc.push(0xE0 | (cp >> 12));
      enc.push(0x80 | ((cp >> 6) & 0x3F));
      enc.push(0x80 | (cp & 0x3F));
    } else {
      enc.push(0xF0 | (cp >> 18));
      enc.push(0x80 | ((cp >> 12) & 0x3F));
      enc.push(0x80 | ((cp >> 6) & 0x3F));
      enc.push(0x80 | (cp & 0x3F));
    }
  }
  const out = new Uint8Array(enc.length);
  for (let i = 0; i < enc.length; i++) out[i] = enc[i];
  return out;
}

// ---- single-byte constants ----

export const ENTER: Uint8Array     = new Uint8Array([0x0D]);  // \r
export const BACKSPACE: Uint8Array = new Uint8Array([0x7F]);  // most shells expect DEL, not BS
export const TAB: Uint8Array       = new Uint8Array([0x09]);
export const ESC: Uint8Array       = new Uint8Array([0x1B]);

// Ctrl+letter → 0x01..0x1A. letter must be 'a'..'z' / 'A'..'Z'.
export function ctrl(letter: string): Uint8Array {
  const code = letter.toUpperCase().charCodeAt(0);
  if (code < 0x40 || code > 0x5F) return new Uint8Array(0);
  return new Uint8Array([code & 0x1F]);
}

// Alt+text → ESC + text bytes.
export function alt(text: string): Uint8Array {
  const t = utf8Encode(text);
  const out = new Uint8Array(t.length + 1);
  out[0] = 0x1B;
  out.set(t, 1);
  return out;
}

// ---- cursor / nav keys ----
// DECCKM (appCursorKeys): true → ESC O X, false → ESC [ X.

export function arrowUp(app: boolean):    Uint8Array { return bytes(app ? '\x1bOA' : '\x1b[A'); }
export function arrowDown(app: boolean):  Uint8Array { return bytes(app ? '\x1bOB' : '\x1b[B'); }
export function arrowRight(app: boolean): Uint8Array { return bytes(app ? '\x1bOC' : '\x1b[C'); }
export function arrowLeft(app: boolean):  Uint8Array { return bytes(app ? '\x1bOD' : '\x1b[D'); }

export function home(app: boolean):  Uint8Array { return bytes(app ? '\x1bOH' : '\x1b[H'); }
export function end(app: boolean):   Uint8Array { return bytes(app ? '\x1bOF' : '\x1b[F'); }
export function pageUp():            Uint8Array { return bytes('\x1b[5~'); }
export function pageDown():          Uint8Array { return bytes('\x1b[6~'); }
export function insertKey():         Uint8Array { return bytes('\x1b[2~'); }
export function deleteKey():         Uint8Array { return bytes('\x1b[3~'); }

// Function keys (xterm style F1..F4 = SS3; F5..F12 = CSI ~)
export function fnKey(n: number): Uint8Array {
  switch (n) {
    case 1:  return bytes('\x1bOP');
    case 2:  return bytes('\x1bOQ');
    case 3:  return bytes('\x1bOR');
    case 4:  return bytes('\x1bOS');
    case 5:  return bytes('\x1b[15~');
    case 6:  return bytes('\x1b[17~');
    case 7:  return bytes('\x1b[18~');
    case 8:  return bytes('\x1b[19~');
    case 9:  return bytes('\x1b[20~');
    case 10: return bytes('\x1b[21~');
    case 11: return bytes('\x1b[23~');
    case 12: return bytes('\x1b[24~');
    default: return new Uint8Array(0);
  }
}
