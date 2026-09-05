// Williams-style VT500 state machine, byte-oriented, emits actions to a sink.
// M5 baseline: supports Ground / Escape / CSI / OSC; DCS handled by ignoring
// payload until ST. UTF-8 multi-byte sequences are accumulated in Ground state
// and emitted as a single `print(codepoint)`.

export interface VtActionSink {
  print(codepoint: number): void;
  execute(byte: number): void;
  csiDispatch(prefix: string, params: number[], intermediates: string, finalByte: string): void;
  oscDispatch(command: number, data: string): void;
  escDispatch(intermediates: string, finalByte: string): void;
}

enum State {
  Ground = 0,
  Escape,
  EscapeIntermediate,
  CsiEntry,
  CsiParam,
  CsiIntermediate,
  CsiIgnore,
  OscString,
  DcsIgnore,        // collapse DCS / SOS / PM / APC into one "wait for ST" state
}

const MAX_PARAMS = 16;
const MAX_OSC_LEN = 4096;

export class VtParser {
  private sink: VtActionSink;
  private state: State = State.Ground;

  private params: number[] = [];
  private currentParam: number = 0;
  private currentParamSet: boolean = false;
  private prefix: string = '';
  private intermediates: string = '';
  private oscBuffer: string = '';

  // UTF-8 accumulator
  private utf8CodePoint: number = 0;
  private utf8Remaining: number = 0;

  constructor(sink: VtActionSink) {
    this.sink = sink;
  }

  feed(bytes: Uint8Array): void {
    for (let i = 0; i < bytes.length; i++) {
      this.processByte(bytes[i]);
    }
  }

  private processByte(b: number): void {
    // Anywhere: ESC always resets to Escape state (per xterm).
    if (b === 0x1B) {
      // If we were in OSC and saw ESC, next byte (likely '\') terminates OSC via ESC\.
      // We can simplify: on ESC, dispatch any pending OSC first.
      if (this.state === State.OscString) {
        this.dispatchOsc();
      }
      this.enterEscape();
      return;
    }
    // Anywhere: CAN/SUB cancel and return to Ground.
    if (b === 0x18 || b === 0x1A) {
      this.state = State.Ground;
      this.utf8Remaining = 0;
      return;
    }

    switch (this.state) {
      case State.Ground:           this.groundByte(b);   break;
      case State.Escape:           this.escapeByte(b);   break;
      case State.EscapeIntermediate: this.escIntByte(b); break;
      case State.CsiEntry:         this.csiEntryByte(b); break;
      case State.CsiParam:         this.csiParamByte(b); break;
      case State.CsiIntermediate:  this.csiIntByte(b);   break;
      case State.CsiIgnore:        this.csiIgnoreByte(b);break;
      case State.OscString:        this.oscByte(b);      break;
      case State.DcsIgnore:        this.dcsIgnoreByte(b);break;
    }
  }

  // ---- Ground ----

  private groundByte(b: number): void {
    if (b < 0x20) {
      // C0 control
      this.utf8Remaining = 0;
      this.sink.execute(b);
      return;
    }
    if (b === 0x7F) {
      // DEL: ignore in Ground (per spec); some terminals execute. Skip.
      return;
    }
    if (b < 0x80) {
      // ASCII printable
      this.utf8Remaining = 0;
      this.sink.print(b);
      return;
    }
    // UTF-8 multi-byte
    if (this.utf8Remaining === 0) {
      if (b < 0xC0) {
        // Stray continuation byte — invalid, emit replacement
        this.sink.print(0xFFFD);
      } else if (b < 0xE0) {
        this.utf8CodePoint = b & 0x1F;
        this.utf8Remaining = 1;
      } else if (b < 0xF0) {
        this.utf8CodePoint = b & 0x0F;
        this.utf8Remaining = 2;
      } else if (b < 0xF8) {
        this.utf8CodePoint = b & 0x07;
        this.utf8Remaining = 3;
      } else {
        this.sink.print(0xFFFD);
      }
    } else {
      if ((b & 0xC0) !== 0x80) {
        // Invalid continuation — reset and treat current byte fresh.
        this.utf8Remaining = 0;
        this.sink.print(0xFFFD);
        this.groundByte(b);
        return;
      }
      this.utf8CodePoint = (this.utf8CodePoint << 6) | (b & 0x3F);
      this.utf8Remaining--;
      if (this.utf8Remaining === 0) {
        this.sink.print(this.utf8CodePoint);
      }
    }
  }

  // ---- Escape ----

  private enterEscape(): void {
    this.state = State.Escape;
    this.params = [];
    this.currentParam = 0;
    this.currentParamSet = false;
    this.prefix = '';
    this.intermediates = '';
    this.utf8Remaining = 0;
  }

  private escapeByte(b: number): void {
    if (b >= 0x20 && b <= 0x2F) {
      // Intermediate (e.g. ESC ( for charset)
      this.intermediates += String.fromCharCode(b);
      this.state = State.EscapeIntermediate;
      return;
    }
    if (b === 0x5B) { this.state = State.CsiEntry; return; }       // [
    if (b === 0x5D) { this.state = State.OscString; this.oscBuffer = ''; return; }  // ]
    if (b === 0x50 || b === 0x58 || b === 0x5E || b === 0x5F) {
      // DCS / SOS / PM / APC — ignore payload until ST.
      this.state = State.DcsIgnore;
      return;
    }
    if (b >= 0x30 && b <= 0x7E) {
      this.sink.escDispatch(this.intermediates, String.fromCharCode(b));
      this.state = State.Ground;
      return;
    }
    if (b < 0x20) {
      this.sink.execute(b);
      return;
    }
    // Otherwise stay in Escape (shouldn't really happen).
  }

  private escIntByte(b: number): void {
    if (b >= 0x20 && b <= 0x2F) {
      this.intermediates += String.fromCharCode(b);
      return;
    }
    if (b >= 0x30 && b <= 0x7E) {
      this.sink.escDispatch(this.intermediates, String.fromCharCode(b));
      this.state = State.Ground;
      return;
    }
    if (b < 0x20) this.sink.execute(b);
  }

  // ---- CSI ----

  private csiEntryByte(b: number): void {
    if (b < 0x20) { this.sink.execute(b); return; }
    if (b >= 0x30 && b <= 0x39) {                  // digit
      this.currentParam = b - 0x30;
      this.currentParamSet = true;
      this.state = State.CsiParam;
      return;
    }
    if (b === 0x3B) {                              // ;
      this.pushParam();
      this.state = State.CsiParam;
      return;
    }
    if (b >= 0x3C && b <= 0x3F) {                  // < = > ?
      this.prefix += String.fromCharCode(b);
      this.state = State.CsiParam;
      return;
    }
    if (b >= 0x20 && b <= 0x2F) {                  // intermediate
      this.intermediates += String.fromCharCode(b);
      this.state = State.CsiIntermediate;
      return;
    }
    if (b >= 0x40 && b <= 0x7E) {
      this.pushParam();
      this.sink.csiDispatch(this.prefix, this.params, this.intermediates, String.fromCharCode(b));
      this.state = State.Ground;
      return;
    }
    this.state = State.CsiIgnore;
  }

  private csiParamByte(b: number): void {
    if (b < 0x20) { this.sink.execute(b); return; }
    if (b >= 0x30 && b <= 0x39) {
      this.currentParam = this.currentParam * 10 + (b - 0x30);
      if (this.currentParam > 0x7FFFFFFF) this.currentParam = 0x7FFFFFFF;
      this.currentParamSet = true;
      return;
    }
    if (b === 0x3B || b === 0x3A) {  // ; or :  (treat both as separator; xterm allows : for SGR sub-params)
      this.pushParam();
      return;
    }
    if (b >= 0x3C && b <= 0x3F) {
      this.state = State.CsiIgnore;
      return;
    }
    if (b >= 0x20 && b <= 0x2F) {
      this.intermediates += String.fromCharCode(b);
      this.state = State.CsiIntermediate;
      return;
    }
    if (b >= 0x40 && b <= 0x7E) {
      this.pushParam();
      this.sink.csiDispatch(this.prefix, this.params, this.intermediates, String.fromCharCode(b));
      this.state = State.Ground;
      return;
    }
    this.state = State.CsiIgnore;
  }

  private csiIntByte(b: number): void {
    if (b < 0x20) { this.sink.execute(b); return; }
    if (b >= 0x20 && b <= 0x2F) {
      this.intermediates += String.fromCharCode(b);
      return;
    }
    if (b >= 0x30 && b <= 0x3F) {
      this.state = State.CsiIgnore;
      return;
    }
    if (b >= 0x40 && b <= 0x7E) {
      this.pushParam();
      this.sink.csiDispatch(this.prefix, this.params, this.intermediates, String.fromCharCode(b));
      this.state = State.Ground;
      return;
    }
    this.state = State.CsiIgnore;
  }

  private csiIgnoreByte(b: number): void {
    if (b >= 0x40 && b <= 0x7E) this.state = State.Ground;
  }

  private pushParam(): void {
    if (this.params.length < MAX_PARAMS) {
      this.params.push(this.currentParamSet ? this.currentParam : 0);
    }
    this.currentParam = 0;
    this.currentParamSet = false;
  }

  // ---- OSC ----

  private oscByte(b: number): void {
    if (b === 0x07) {              // BEL terminator
      this.dispatchOsc();
      this.state = State.Ground;
      return;
    }
    // ESC is handled at the top of processByte (terminates and re-enters Escape).
    if (this.oscBuffer.length < MAX_OSC_LEN) {
      this.oscBuffer += String.fromCharCode(b);
    }
  }

  private dispatchOsc(): void {
    // OSC format: <command>;<data>   e.g. "0;window title"
    const semi = this.oscBuffer.indexOf(';');
    let cmd = 0;
    let data = '';
    if (semi < 0) {
      const n = parseInt(this.oscBuffer, 10);
      if (!isNaN(n)) cmd = n;
    } else {
      const n = parseInt(this.oscBuffer.substring(0, semi), 10);
      if (!isNaN(n)) cmd = n;
      data = this.oscBuffer.substring(semi + 1);
    }
    this.sink.oscDispatch(cmd, data);
    this.oscBuffer = '';
  }

  // ---- DCS / SOS / PM / APC: swallow until ST (ESC \) ----

  private dcsIgnoreByte(_b: number): void {
    // No-op; ESC handling at top of processByte will terminate.
  }
}
