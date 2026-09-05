// SGR attributes packed into a class. fg/bg encoding:
//   -1              : default (use theme's default fg/bg)
//   0..15           : ANSI 16 (normal + bright)
//   16..255         : ANSI 256-color index
//   >= 0x01000000   : truecolor; low 24 bits are 0xRRGGBB

export const COLOR_DEFAULT = -1;
export const TRUECOLOR_FLAG = 0x01000000;

export function makeTruecolor(r: number, g: number, b: number): number {
  return TRUECOLOR_FLAG | ((r & 0xFF) << 16) | ((g & 0xFF) << 8) | (b & 0xFF);
}

export function isTruecolor(c: number): boolean {
  return c >= TRUECOLOR_FLAG;
}

export class SgrAttrs {
  fg: number = COLOR_DEFAULT;
  bg: number = COLOR_DEFAULT;
  bold: boolean = false;
  faint: boolean = false;
  italic: boolean = false;
  underline: boolean = false;
  blink: boolean = false;
  reverse: boolean = false;
  hidden: boolean = false;
  strikethrough: boolean = false;

  clone(): SgrAttrs {
    const r = new SgrAttrs();
    r.fg = this.fg; r.bg = this.bg;
    r.bold = this.bold; r.faint = this.faint; r.italic = this.italic;
    r.underline = this.underline; r.blink = this.blink; r.reverse = this.reverse;
    r.hidden = this.hidden; r.strikethrough = this.strikethrough;
    return r;
  }

  equals(o: SgrAttrs): boolean {
    return this.fg === o.fg && this.bg === o.bg
        && this.bold === o.bold && this.faint === o.faint
        && this.italic === o.italic && this.underline === o.underline
        && this.blink === o.blink && this.reverse === o.reverse
        && this.hidden === o.hidden && this.strikethrough === o.strikethrough;
  }

  reset(): void {
    this.fg = COLOR_DEFAULT; this.bg = COLOR_DEFAULT;
    this.bold = false; this.faint = false; this.italic = false;
    this.underline = false; this.blink = false; this.reverse = false;
    this.hidden = false; this.strikethrough = false;
  }
}

// A single grid cell.
// width = 0 → continuation slot of the previous wide cell (renderer skips).
// width = 1 → normal narrow char.
// width = 2 → leading half of a wide char (next slot is the continuation).
export class Cell {
  ch: string = ' ';
  width: number = 1;
  attrs: SgrAttrs = new SgrAttrs();

  reset(): void {
    this.ch = ' ';
    this.width = 1;
    this.attrs.reset();
  }
}
