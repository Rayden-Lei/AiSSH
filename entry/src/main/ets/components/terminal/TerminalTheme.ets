import { isTruecolor, TRUECOLOR_FLAG } from '../../core/terminal/Cell';

export class TerminalTheme {
  // Font — JetBrains Mono bundled in rawfile/fonts/, registered via font.registerFont.
  // familyName must match the registerFont call in TerminalView.aboutToAppear.
  fontSize: number = 10;
  fontFamily: string = 'CascadiaMono';
  fontFamilyBold: string = 'CascadiaMono-Bold';

  cellWidth: number = 6;
  // 行高 1.3× 字号（13/10）：终端紧凑惯例（xterm ≈1.2×）。16（1.6×）视觉过松，
  // 同屏行数也少。改这里即可全链生效：TerminalTabs/TerminalCanvas 布局与
  // HostList 连接时的 PTY 尺寸估算共用本值。
  cellHeight: number = 13;
  padding: number = 2;

  // Colors
  background: string = '#0c0c0c';
  foreground: string = '#cccccc';
  cursor: string = '#00cc00';
  cursorTextColor: string = '#0c0c0c';

  // ANSI 16 色表（readonly 公开：TerminalCanvasRenderer 按颜色反查图集 key 用）。
  readonly ansi16: string[] = [
    '#000000', '#cd3131', '#0dbc79', '#e5e510',
    '#2472c8', '#bc3fbc', '#11a8cd', '#e5e5e5',
    '#666666', '#f14c4c', '#23d18b', '#f5f543',
    '#3b8eea', '#d670d6', '#29b8db', '#ffffff',
  ];

  resolveColor(code: number, isFg: boolean): string {
    if (code < 0) return isFg ? this.foreground : this.background;
    if (isTruecolor(code)) {
      const rgb = code & 0xFFFFFF;
      return `#${rgb.toString(16).padStart(6, '0')}`;
    }
    if (code < 16) return this.ansi16[code];
    if (code < 232) {
      const i = code - 16;
      const r = Math.floor(i / 36);
      const g = Math.floor((i % 36) / 6);
      const b = i % 6;
      const conv = (v: number): number => v === 0 ? 0 : 55 + v * 40;
      return rgbHex(conv(r), conv(g), conv(b));
    }
    const gray = 8 + (code - 232) * 10;
    return rgbHex(gray, gray, gray);
  }
}

function rgbHex(r: number, g: number, b: number): string {
  const hex = ((r & 0xFF) << 16) | ((g & 0xFF) << 8) | (b & 0xFF);
  return `#${hex.toString(16).padStart(6, '0')}`;
}
