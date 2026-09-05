import { ScreenBuffer } from './ScreenBuffer';
import { VtActionSink } from './VtParser';
import { makeTruecolor, COLOR_DEFAULT } from './Cell';

// Translates parser actions into ScreenBuffer mutations.
// Coverage targets: bash prompt rendering, ls --color, vim, htop, less.

export interface DispatcherIO {
  // Some queries (DSR, primary device attrs) require writing bytes back to the host.
  write(bytes: Uint8Array): void;
}

export class VtDispatcher implements VtActionSink {
  buffer: ScreenBuffer;
  private io: DispatcherIO;
  private title: string = '';

  constructor(buffer: ScreenBuffer, io: DispatcherIO) {
    this.buffer = buffer;
    this.io = io;
  }

  currentTitle(): string { return this.title; }

  // ---- VtActionSink ----

  print(codepoint: number): void {
    this.buffer.writeChar(codepoint);
  }

  execute(byte: number): void {
    switch (byte) {
      case 0x07: /* BEL */ break;
      case 0x08: this.buffer.backspace(); break;
      case 0x09: this.buffer.tab(); break;
      case 0x0A: case 0x0B: case 0x0C: this.buffer.lineFeed(); break;
      case 0x0D: this.buffer.carriageReturn(); break;
      case 0x05: case 0x0E: case 0x0F: break;  // ENQ, SO, SI — charset shifts, M5 ignores
      default: break;
    }
  }

  escDispatch(intermediates: string, finalByte: string): void {
    if (intermediates.length === 0) {
      switch (finalByte) {
        case 'c': this.buffer.resetAll(); return;
        case '7': this.buffer.saveCursor(); return;
        case '8': this.buffer.restoreCursor(); return;
        case 'D': this.buffer.lineFeed(); return;          // IND
        case 'E':                                          // NEL
          this.buffer.carriageReturn();
          this.buffer.lineFeed();
          return;
        case 'M': this.buffer.reverseLineFeed(); return;   // RI
        case '=': case '>': return;                        // keypad mode toggle (ignored)
        default: return;
      }
    }
    // Charset designation ( ESC ( B / ESC ) 0 etc ) — ignore for M5; we always render UTF-8.
  }

  csiDispatch(prefix: string, params: number[], intermediates: string, finalByte: string): void {
    const p = (i: number, def: number): number =>
      (i < params.length && params[i] > 0) ? params[i] : def;

    switch (finalByte) {
      case 'A': this.buffer.cursorUp(p(0, 1)); return;
      case 'B': this.buffer.cursorDown(p(0, 1)); return;
      case 'C': this.buffer.cursorForward(p(0, 1)); return;
      case 'D': this.buffer.cursorBack(p(0, 1)); return;
      case 'E':
        this.buffer.cursorDown(p(0, 1));
        this.buffer.carriageReturn();
        return;
      case 'F':
        this.buffer.cursorUp(p(0, 1));
        this.buffer.carriageReturn();
        return;
      case 'G': case '`':
        this.buffer.cursorToColumn(p(0, 1) - 1);
        return;
      case 'H': case 'f': {
        const row = p(0, 1) - 1;
        const col = p(1, 1) - 1;
        this.buffer.cursorTo(col, row);
        return;
      }
      case 'I':  // CHT — horizontal tab N times
        for (let i = 0; i < p(0, 1); i++) this.buffer.tab();
        return;
      case 'J':
        this.buffer.eraseInDisplay(params.length > 0 ? params[0] : 0);
        return;
      case 'K':
        this.buffer.eraseInLine(params.length > 0 ? params[0] : 0);
        return;
      case 'L': this.buffer.insertLines(p(0, 1)); return;
      case 'M': this.buffer.deleteLines(p(0, 1)); return;
      case 'P': this.buffer.deleteChars(p(0, 1)); return;
      case 'S': this.buffer.scrollUp(p(0, 1)); return;
      case 'T': this.buffer.scrollDown(p(0, 1)); return;
      case 'X': {
        // ECH — erase N chars starting at cursor without moving.
        const row = this.buffer.buffer()[this.buffer.cursorY];
        const n = Math.min(p(0, 1), this.buffer.cols - this.buffer.cursorX);
        const sgr = this.buffer.currentSgr;
        for (let i = 0; i < n; i++) {
          const c = row[this.buffer.cursorX + i];
          c.ch = ' '; c.width = 1; c.attrs = sgr.clone();
        }
        this.buffer.markRowDirty(this.buffer.cursorY);
        return;
      }
      case '@': {
        // ICH — insert blank chars at cursor.
        // ScreenBuffer.insertChars writes blanks then pushes the rest right.
        // We approximate by manually shifting.
        const row = this.buffer.buffer()[this.buffer.cursorY];
        const n = Math.min(p(0, 1), this.buffer.cols - this.buffer.cursorX);
        for (let x = this.buffer.cols - 1; x >= this.buffer.cursorX + n; x--) {
          const src = row[x - n], dst = row[x];
          dst.ch = src.ch; dst.width = src.width; dst.attrs = src.attrs.clone();
        }
        for (let x = this.buffer.cursorX; x < this.buffer.cursorX + n; x++) {
          row[x].ch = ' '; row[x].width = 1; row[x].attrs = this.buffer.currentSgr.clone();
        }
        this.buffer.markRowDirty(this.buffer.cursorY);
        return;
      }
      case 'd': this.buffer.cursorToRow(p(0, 1) - 1); return;
      case 'r': {
        const top = (params.length > 0 ? params[0] : 1) - 1;
        const bottom = (params.length > 1 ? params[1] : this.buffer.rows) - 1;
        this.buffer.setScrollRegion(top, bottom);
        return;
      }
      case 'h': this.handleMode(prefix, params, true); return;
      case 'l': this.handleMode(prefix, params, false); return;
      case 'm': this.handleSgr(params); return;
      case 'n': this.handleDsr(params); return;
      case 'c':
        // Primary Device Attributes — answer "VT102" (ESC [ ? 6 c) so apps that probe don't hang.
        if (prefix === '' || prefix === '>') {
          const reply = '\x1b[?6c';
          const bytes = new Uint8Array(reply.length);
          for (let i = 0; i < reply.length; i++) bytes[i] = reply.charCodeAt(i);
          this.io.write(bytes);
        }
        return;
      case 's': this.buffer.saveCursor(); return;
      case 'u': this.buffer.restoreCursor(); return;
      default: return;
    }
  }

  oscDispatch(command: number, data: string): void {
    if (command === 0 || command === 1 || command === 2) {
      this.title = data;
    }
    // Others (4=palette, 8=hyperlink, 10/11=fg/bg defaults, 52=clipboard, ...) — ignore for M5.
  }

  // ---- handlers ----

  private handleMode(prefix: string, params: number[], set: boolean): void {
    if (prefix !== '?') {
      // ANSI modes — M5 baseline: only IRM (4) and LNM (20) are sometimes hit; ignore.
      return;
    }
    for (let i = 0; i < params.length; i++) {
      const m = params[i];
      switch (m) {
        case 1: this.buffer.appCursorKeys = set; break;
        case 6: this.buffer.originMode = set; this.buffer.cursorTo(0, 0); break;
        case 7: this.buffer.wrapMode = set; break;
        case 25: this.buffer.cursorVisible = set; this.buffer.markAllDirty(); break;
        case 47:
        case 1047:
          if (set) this.buffer.switchToAlternate(false);
          else this.buffer.switchToPrimary(false);
          break;
        case 1048:
          if (set) this.buffer.saveCursor();
          else this.buffer.restoreCursor();
          break;
        case 1049:
          if (set) this.buffer.switchToAlternate(true);
          else this.buffer.switchToPrimary(true);
          break;
        case 2004: /* bracketed paste — ignore */ break;
        default: break;
      }
    }
  }

  private handleDsr(params: number[]): void {
    const p = params.length > 0 ? params[0] : 0;
    if (p === 5) {
      // Status report: OK
      const reply = '\x1b[0n';
      const bytes = new Uint8Array(reply.length);
      for (let i = 0; i < reply.length; i++) bytes[i] = reply.charCodeAt(i);
      this.io.write(bytes);
    } else if (p === 6) {
      // Cursor Position Report
      const reply = `\x1b[${this.buffer.cursorY + 1};${this.buffer.cursorX + 1}R`;
      const bytes = new Uint8Array(reply.length);
      for (let i = 0; i < reply.length; i++) bytes[i] = reply.charCodeAt(i);
      this.io.write(bytes);
    }
  }

  private handleSgr(params: number[]): void {
    if (params.length === 0) { this.buffer.currentSgr.reset(); return; }
    const sgr = this.buffer.currentSgr;
    let i = 0;
    while (i < params.length) {
      const c = params[i];
      switch (c) {
        case 0:  sgr.reset(); break;
        case 1:  sgr.bold = true; break;
        case 2:  sgr.faint = true; break;
        case 3:  sgr.italic = true; break;
        case 4:  sgr.underline = true; break;
        case 5: case 6: sgr.blink = true; break;
        case 7:  sgr.reverse = true; break;
        case 8:  sgr.hidden = true; break;
        case 9:  sgr.strikethrough = true; break;
        case 22: sgr.bold = false; sgr.faint = false; break;
        case 23: sgr.italic = false; break;
        case 24: sgr.underline = false; break;
        case 25: sgr.blink = false; break;
        case 27: sgr.reverse = false; break;
        case 28: sgr.hidden = false; break;
        case 29: sgr.strikethrough = false; break;
        case 39: sgr.fg = COLOR_DEFAULT; break;
        case 49: sgr.bg = COLOR_DEFAULT; break;
        case 38:
        case 48: {
          const isFg = c === 38;
          if (i + 1 >= params.length) { i++; break; }
          const mode = params[i + 1];
          if (mode === 5 && i + 2 < params.length) {
            const idx = params[i + 2];
            if (isFg) sgr.fg = idx; else sgr.bg = idx;
            i += 3;
            continue;
          } else if (mode === 2 && i + 4 < params.length) {
            const r = params[i + 2], g = params[i + 3], b = params[i + 4];
            const col = makeTruecolor(r, g, b);
            if (isFg) sgr.fg = col; else sgr.bg = col;
            i += 5;
            continue;
          }
          i++;
          break;
        }
        default:
          if (c >= 30 && c <= 37) { sgr.fg = c - 30; }
          else if (c >= 40 && c <= 47) { sgr.bg = c - 40; }
          else if (c >= 90 && c <= 97) { sgr.fg = c - 90 + 8; }
          else if (c >= 100 && c <= 107) { sgr.bg = c - 100 + 8; }
          break;
      }
      i++;
    }
  }
}
