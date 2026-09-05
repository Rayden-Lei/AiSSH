// Canvas 2D 渲染后端：默认前景色字符 drawImage 图集字节（TerminalAtlas，零合成），
// 绕开 ctx.font 不吃 registerFont 字体的坑；彩色字符与图集未收录字符
// （CJK/emoji）fillText 系统字体回退——运行时染色已禁（真机教训：整图合成
// 在真彩色主题下打爆主线程），前景色的精确着色留给 GPU 后端。
// 与 Text 后端同一数据契约（screenBuffer + theme + tick），由 TerminalView
// 按设置二选一挂树。V1 整屏重绘，脏行/上行合并留待实测帧率。
// 斜体暂用正体渲染（图集未烘焙 italic 变体），下划线/删除线画线。

import { ScreenBuffer } from '../../core/terminal/ScreenBuffer';
import { Cell } from '../../core/terminal/Cell';
import { TerminalTheme } from './TerminalTheme';
import { TerminalAtlas } from './TerminalAtlas';
import { display } from '@kit.ArkUI';

@Component
export struct TerminalCanvasRenderer {
  screenBuffer: ScreenBuffer = new ScreenBuffer(80, 24);
  theme: TerminalTheme = new TerminalTheme();
  atlas: TerminalAtlas | undefined = undefined;
  @Prop @Watch('onTick') tick: number = 0;
  private context: CanvasRenderingContext2D =
    new CanvasRenderingContext2D(new RenderingContextSettings(true));
  // 屏幕密度（px per vp）：drawImage 源坐标单位换算用。取不到时回落烘焙倍率
  // （两者同值才有 1:1 物理映射，烘焙倍率即按主流机型 DPR 选的 3）。
  private pxPerVp: number = (() => {
    try {
      return display.getDefaultDisplaySync().densityPixels;
    } catch (_e) {
      return 3;
    }
  })();

  onTick(): void {
    this.draw();
  }

  private vpCellWidth(): number {
    return this.atlas !== undefined
      ? this.atlas.metrics.cellWidth / this.atlas.metrics.scale
      : this.theme.cellWidth;
  }

  private vpCellHeight(): number {
    return this.atlas !== undefined
      ? this.atlas.metrics.cellHeight / this.atlas.metrics.scale
      : this.theme.cellHeight;
  }

  // 解析后前景色 → 图集 key：默认前景色 'default'，ANSI 16 色 → 序号串，其余 null。
  private colorKeyOf(t: TerminalTheme, color: string): string | null {
    if (color === t.foreground) {
      return 'default';
    }
    for (let i = 0; i < t.ansi16.length; i++) {
      if (t.ansi16[i] === color) {
        return i.toString();
      }
    }
    return null;
  }

  private draw(): void {
    const atlas = this.atlas;
    if (atlas === undefined || !atlas.ready) {
      return; // 图集未就绪（首帧竞态）：tick 置位后重绘，不必处理
    }
    const ctx = this.context;
    const t = this.theme;
    const m = atlas.metrics;
    const cw = this.vpCellWidth();
    const chh = this.vpCellHeight();
    const buf = this.screenBuffer.buffer();
    const w = this.screenBuffer.cols * cw;
    const h = this.screenBuffer.rows * chh;
    ctx.fillStyle = t.background;
    ctx.fillRect(0, 0, w, h);
    for (let y = 0; y < this.screenBuffer.rows; y++) {
      const row = buf[y];
      if (row === undefined) {
        continue;
      }
      const hasCursor: boolean =
        this.screenBuffer.cursorVisible && this.screenBuffer.cursorY === y;
      const cx: number = this.screenBuffer.cursorX;
      for (let x = 0; x < this.screenBuffer.cols; x++) {
        const c: Cell = row[x];
        if (c === undefined || c.width === 0) {
          continue;
        }
        const spanW: number = cw * (c.width > 1 ? c.width : 1);
        const isCursor: boolean = hasCursor && x === cx;
        let fg = t.resolveColor(c.attrs.fg, true);
        let bg = t.resolveColor(c.attrs.bg, false);
        if (c.attrs.reverse) {
          const tmp = fg;
          fg = bg;
          bg = tmp;
        }
        if (isCursor) {
          bg = t.cursor;
        }
        if (c.attrs.hidden) {
          fg = bg;
        }
        // 背景块：与默认底同色跳过，省一次 fillRect。
        if (bg !== t.background) {
          ctx.fillStyle = bg;
          ctx.fillRect(x * cw, y * chh, spanW, chh);
        }
        const ch: string = c.ch === '' ? ' ' : c.ch;
        const glyphColor: string = isCursor ? t.cursorTextColor : fg;
        // 颜色 → 图集 key（'default' / ANSI 序号 / null=未烘焙走 fillText）。
        const colorKey: string | null = isCursor ? null : this.colorKeyOf(t, glyphColor);
        const idx: number = colorKey !== null ? atlas.indexOf(ch) : -1;
        const glyph = colorKey !== null ? atlas.glyphByColorKey(colorKey, c.attrs.bold)
          : undefined;
        if (idx >= 0 && idx < m.count && glyph !== undefined) {
          // 预染色图集直取（零合成）。源坐标必须用 vp（PixelMap 在 API 18+
          // 按 vp 解释，图集像素 / 屏幕密度），目标 6x13vp ↔ 源 18x39px 物理上 1:1。
          ctx.drawImage(glyph,
            (idx % m.cols) * m.cellWidth / this.pxPerVp,
            Math.floor(idx / m.cols) * m.cellHeight / this.pxPerVp,
            m.cellWidth / this.pxPerVp, m.cellHeight / this.pxPerVp,
            x * cw, y * chh, cw, chh);
        } else {
          // 256 色/truecolor / 光标字形 / 图集未收录（CJK/emoji）：系统字体 fillText。
          ctx.font = (c.attrs.bold ? 'bold ' : '') + t.fontSize.toString() + 'px monospace';
          ctx.fillStyle = glyphColor;
          ctx.fillText(ch, x * cw, y * chh + chh - 3);
        }
        if (c.attrs.underline) {
          ctx.fillStyle = glyphColor;
          ctx.fillRect(x * cw, y * chh + chh - 1, spanW, 1);
        }
        if (c.attrs.strikethrough) {
          ctx.fillStyle = glyphColor;
          ctx.fillRect(x * cw, y * chh + chh / 2, spanW, 1);
        }
      }
    }
  }

  build() {
    Column() {
      Canvas(this.context)
        .width(this.screenBuffer.cols * this.vpCellWidth())
        .height(this.screenBuffer.rows * this.vpCellHeight())
        .onReady((): void => { this.draw(); })
    }
    .width('100%')
    .backgroundColor(this.theme.background)
    .padding(this.theme.padding)
    .clip(true)
  }
}
