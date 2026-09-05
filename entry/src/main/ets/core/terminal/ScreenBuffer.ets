import { Cell, SgrAttrs, COLOR_DEFAULT } from './Cell';
import { charWidth } from './UnicodeWidth';

export type BufferKind = 'primary' | 'alternate';

// One terminal "screen" — a 2D grid + cursor + scroll region + active SGR + mode flags.
// Two buffers (primary / alternate) per xterm convention; vim/htop/less use the
// alternate buffer so leaving them restores the prior shell screen.
// M5 baseline: no scrollback ring (lines scrolled off the top are discarded);
// will add in M5.5 if needed.

export class ScreenBuffer {
  cols: number;
  rows: number;

  private primary: Cell[][];
  private alternate: Cell[][];
  active: BufferKind = 'primary';

  cursorX: number = 0;
  cursorY: number = 0;
  private savedCursorX: number = 0;
  private savedCursorY: number = 0;
  private savedSgr: SgrAttrs = new SgrAttrs();

  // Scroll region (0-based, inclusive)
  scrollTop: number = 0;
  scrollBottom: number;

  currentSgr: SgrAttrs = new SgrAttrs();

  // Mode flags
  wrapMode: boolean = true;             // DECAWM
  appCursorKeys: boolean = false;        // DECCKM
  cursorVisible: boolean = true;         // DECTCEM
  originMode: boolean = false;           // DECOM (cursor relative to scroll region)

  // Deferred wrap (xterm semantics: cursor "hangs" at last column until next write).
  private wrapPending: boolean = false;

  // Dirty row tracking for partial redraw.
  dirtyRowSet: Set<number> = new Set<number>();

  constructor(cols: number, rows: number) {
    this.cols = cols;
    this.rows = rows;
    this.scrollBottom = rows - 1;
    this.primary = this.makeBuffer(cols, rows);
    this.alternate = this.makeBuffer(cols, rows);
    this.markAllDirty();
  }

  private makeBuffer(cols: number, rows: number): Cell[][] {
    const buf: Cell[][] = new Array<Cell[]>(rows);
    for (let y = 0; y < rows; y++) {
      const row: Cell[] = new Array<Cell>(cols);
      for (let x = 0; x < cols; x++) row[x] = new Cell();
      buf[y] = row;
    }
    return buf;
  }

  buffer(): Cell[][] {
    return this.active === 'primary' ? this.primary : this.alternate;
  }

  markRowDirty(y: number): void {
    if (y >= 0 && y < this.rows) this.dirtyRowSet.add(y);
  }

  markAllDirty(): void {
    for (let y = 0; y < this.rows; y++) this.dirtyRowSet.add(y);
  }

  takeDirtyRows(): number[] {
    const out: number[] = Array.from(this.dirtyRowSet).sort((a, b) => a - b);
    this.dirtyRowSet.clear();
    return out;
  }

  // ---- write paths ----

  writeChar(cp: number): void {
    const w = charWidth(cp);
    if (w === 0) {
      // Combining or zero-width — attach to previous cell (best-effort).
      if (this.cursorX > 0) {
        const c = this.buffer()[this.cursorY][this.cursorX - 1];
        c.ch = c.ch + String.fromCodePoint(cp);
        this.markRowDirty(this.cursorY);
      }
      return;
    }

    if (this.wrapPending && this.wrapMode) {
      this.cursorX = 0;
      this.lineFeed();
      this.wrapPending = false;
    }

    if (w === 2 && this.cursorX >= this.cols - 1) {
      // Wide char doesn't fit — wrap first, leave last column blank with default attrs.
      if (this.wrapMode) {
        if (this.cursorX < this.cols) {
          const last = this.buffer()[this.cursorY][this.cursorX];
          last.ch = ' '; last.width = 1; last.attrs = this.currentSgr.clone();
          this.markRowDirty(this.cursorY);
        }
        this.cursorX = 0;
        this.lineFeed();
      } else {
        // Clamp to last col, just drop the wide char's second half.
        this.cursorX = this.cols - 2;
      }
    }

    const row = this.buffer()[this.cursorY];
    const cell = row[this.cursorX];
    cell.ch = String.fromCodePoint(cp);
    cell.width = w;
    cell.attrs = this.currentSgr.clone();

    if (w === 2 && this.cursorX + 1 < this.cols) {
      const next = row[this.cursorX + 1];
      next.ch = '';
      next.width = 0;
      next.attrs = this.currentSgr.clone();
    }

    this.markRowDirty(this.cursorY);

    this.cursorX += w;
    if (this.cursorX >= this.cols) {
      this.cursorX = this.cols - 1;
      this.wrapPending = true;
    } else {
      this.wrapPending = false;
    }
  }

  // ---- C0 ----

  backspace(): void {
    if (this.cursorX > 0) this.cursorX--;
    this.wrapPending = false;
  }

  carriageReturn(): void {
    this.cursorX = 0;
    this.wrapPending = false;
  }

  lineFeed(): void {
    this.wrapPending = false;
    if (this.cursorY === this.scrollBottom) {
      this.scrollUp(1);
    } else if (this.cursorY < this.rows - 1) {
      this.cursorY++;
    }
  }

  reverseLineFeed(): void {
    this.wrapPending = false;
    if (this.cursorY === this.scrollTop) {
      this.scrollDown(1);
    } else if (this.cursorY > 0) {
      this.cursorY--;
    }
  }

  tab(): void {
    const next = (Math.floor(this.cursorX / 8) + 1) * 8;
    this.cursorX = Math.min(next, this.cols - 1);
    this.wrapPending = false;
  }

  // ---- cursor movement (all 0-based) ----

  cursorUp(n: number): void {
    this.cursorY = Math.max(this.scrollTop, this.cursorY - n);
    this.wrapPending = false;
  }
  cursorDown(n: number): void {
    this.cursorY = Math.min(this.scrollBottom, this.cursorY + n);
    this.wrapPending = false;
  }
  cursorForward(n: number): void {
    this.cursorX = Math.min(this.cols - 1, this.cursorX + n);
    this.wrapPending = false;
  }
  cursorBack(n: number): void {
    this.cursorX = Math.max(0, this.cursorX - n);
    this.wrapPending = false;
  }
  cursorTo(x: number, y: number): void {
    this.cursorX = Math.max(0, Math.min(this.cols - 1, x));
    this.cursorY = Math.max(0, Math.min(this.rows - 1, y));
    this.wrapPending = false;
  }
  cursorToColumn(x: number): void {
    this.cursorX = Math.max(0, Math.min(this.cols - 1, x));
    this.wrapPending = false;
  }
  cursorToRow(y: number): void {
    this.cursorY = Math.max(0, Math.min(this.rows - 1, y));
    this.wrapPending = false;
  }

  saveCursor(): void {
    this.savedCursorX = this.cursorX;
    this.savedCursorY = this.cursorY;
    this.savedSgr = this.currentSgr.clone();
  }
  restoreCursor(): void {
    this.cursorX = this.savedCursorX;
    this.cursorY = this.savedCursorY;
    this.currentSgr = this.savedSgr.clone();
    this.wrapPending = false;
  }

  // ---- erase ----

  eraseInDisplay(mode: number): void {
    if (mode === 0) {
      // From cursor to end of screen
      this.eraseInLine(0);
      for (let y = this.cursorY + 1; y < this.rows; y++) this.clearRow(y);
    } else if (mode === 1) {
      // From beginning of screen to cursor
      for (let y = 0; y < this.cursorY; y++) this.clearRow(y);
      this.eraseInLine(1);
    } else if (mode === 2 || mode === 3) {
      for (let y = 0; y < this.rows; y++) this.clearRow(y);
    }
    this.wrapPending = false;
  }

  eraseInLine(mode: number): void {
    const row = this.buffer()[this.cursorY];
    if (mode === 0) {
      for (let x = this.cursorX; x < this.cols; x++) this.blank(row[x]);
    } else if (mode === 1) {
      for (let x = 0; x <= this.cursorX; x++) this.blank(row[x]);
    } else if (mode === 2) {
      this.clearRow(this.cursorY);
      return;
    }
    this.markRowDirty(this.cursorY);
    this.wrapPending = false;
  }

  insertChars(n: number): void {
    const row = this.buffer()[this.cursorY];
    n = Math.min(n, this.cols - this.cursorX);
    for (let x = this.cols - 1; x >= this.cursorX + n; x--) {
      this.copyCell(row[x - n], row[x]);
    }
    for (let x = this.cursorX; x < this.cursorX + n; x++) this.blank(row[x]);
    this.markRowDirty(this.cursorY);
  }

  deleteChars(n: number): void {
    const row = this.buffer()[this.cursorY];
    n = Math.min(n, this.cols - this.cursorX);
    for (let x = this.cursorX; x < this.cols - n; x++) {
      this.copyCell(row[x + n], row[x]);
    }
    for (let x = this.cols - n; x < this.cols; x++) this.blank(row[x]);
    this.markRowDirty(this.cursorY);
  }

  insertLines(n: number): void {
    if (this.cursorY < this.scrollTop || this.cursorY > this.scrollBottom) return;
    n = Math.min(n, this.scrollBottom - this.cursorY + 1);
    const buf = this.buffer();
    for (let y = this.scrollBottom; y >= this.cursorY + n; y--) {
      buf[y] = buf[y - n];
      this.markRowDirty(y);
    }
    for (let y = this.cursorY; y < this.cursorY + n; y++) {
      buf[y] = this.makeBlankRow();
      this.markRowDirty(y);
    }
  }

  deleteLines(n: number): void {
    if (this.cursorY < this.scrollTop || this.cursorY > this.scrollBottom) return;
    n = Math.min(n, this.scrollBottom - this.cursorY + 1);
    const buf = this.buffer();
    for (let y = this.cursorY; y <= this.scrollBottom - n; y++) {
      buf[y] = buf[y + n];
      this.markRowDirty(y);
    }
    for (let y = this.scrollBottom - n + 1; y <= this.scrollBottom; y++) {
      buf[y] = this.makeBlankRow();
      this.markRowDirty(y);
    }
  }

  // ---- scrolling ----

  scrollUp(n: number): void {
    const buf = this.buffer();
    n = Math.min(n, this.scrollBottom - this.scrollTop + 1);
    for (let y = this.scrollTop; y <= this.scrollBottom - n; y++) {
      buf[y] = buf[y + n];
      this.markRowDirty(y);
    }
    for (let y = this.scrollBottom - n + 1; y <= this.scrollBottom; y++) {
      buf[y] = this.makeBlankRow();
      this.markRowDirty(y);
    }
  }

  scrollDown(n: number): void {
    const buf = this.buffer();
    n = Math.min(n, this.scrollBottom - this.scrollTop + 1);
    for (let y = this.scrollBottom; y >= this.scrollTop + n; y--) {
      buf[y] = buf[y - n];
      this.markRowDirty(y);
    }
    for (let y = this.scrollTop; y < this.scrollTop + n; y++) {
      buf[y] = this.makeBlankRow();
      this.markRowDirty(y);
    }
  }

  setScrollRegion(top: number, bottom: number): void {
    this.scrollTop = Math.max(0, Math.min(this.rows - 1, top));
    this.scrollBottom = Math.max(this.scrollTop, Math.min(this.rows - 1, bottom));
    this.cursorTo(0, this.originMode ? this.scrollTop : 0);
  }

  // ---- modes ----

  switchToAlternate(saveCursor: boolean): void {
    if (this.active === 'alternate') return;
    if (saveCursor) this.saveCursor();
    this.active = 'alternate';
    // Alternate buffer starts cleared.
    for (let y = 0; y < this.rows; y++) this.clearRow(y);
    this.cursorTo(0, 0);
    this.markAllDirty();
  }

  switchToPrimary(restoreCursor: boolean): void {
    if (this.active === 'primary') return;
    this.active = 'primary';
    if (restoreCursor) this.restoreCursor();
    this.markAllDirty();
  }

  resetAll(): void {
    this.cursorTo(0, 0);
    this.currentSgr.reset();
    this.savedSgr.reset();
    this.savedCursorX = 0; this.savedCursorY = 0;
    this.scrollTop = 0; this.scrollBottom = this.rows - 1;
    this.wrapMode = true; this.appCursorKeys = false; this.cursorVisible = true;
    this.originMode = false; this.wrapPending = false;
    for (let y = 0; y < this.rows; y++) {
      this.clearRow(y);
      const altRow = this.alternate[y];
      for (let x = 0; x < this.cols; x++) altRow[x].reset();
    }
    this.markAllDirty();
  }

  // ---- helpers ----

  private blank(c: Cell): void {
    c.ch = ' ';
    c.width = 1;
    c.attrs = this.currentSgr.clone();
  }

  private copyCell(src: Cell, dst: Cell): void {
    dst.ch = src.ch;
    dst.width = src.width;
    dst.attrs = src.attrs.clone();
  }

  private clearRow(y: number): void {
    const row = this.buffer()[y];
    for (let x = 0; x < this.cols; x++) this.blank(row[x]);
    this.markRowDirty(y);
  }

  private makeBlankRow(): Cell[] {
    const row: Cell[] = new Array<Cell>(this.cols);
    for (let x = 0; x < this.cols; x++) {
      const c = new Cell();
      c.attrs = this.currentSgr.clone();
      row[x] = c;
    }
    return row;
  }
}
