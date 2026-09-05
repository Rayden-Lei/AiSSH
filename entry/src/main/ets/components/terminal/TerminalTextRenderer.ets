import { ScreenBuffer } from '../../core/terminal/ScreenBuffer';
import { Cell } from '../../core/terminal/Cell';
import { TerminalTheme } from './TerminalTheme';

// Text 组件渲染后端（原 TerminalCanvas，名实对齐后更名 TerminalTextRenderer）。
// 每行是 Row + 带样式 Text span——字体自然等宽宽度定字宽，无强制网格。
// 是三后端架构中的默认兜底：Canvas/GLES 后端异常时可随时切回。
// 历史注：初版真机用 Canvas 画，因 HarmonyOS Canvas ctx.font 不应用
// font.registerFont() 注册的字体而换成 Text 组件——该坑后来由字形图集
// （TerminalAtlas + TerminalCanvasRenderer）真正解决。

class TermSpan {
  text: string = '';
  fg: string = '';
  bg: string = '';
  bold: boolean = false;
  italic: boolean = false;
  underline: boolean = false;
  strikethrough: boolean = false;
}

@Component
export struct TerminalTextRenderer {
  screenBuffer: ScreenBuffer = new ScreenBuffer(80, 24);
  theme: TerminalTheme = new TerminalTheme();
  @Prop @Watch('onTick') tick: number = 0;
  @State private rowSpans: TermSpan[][] = [];

  aboutToAppear(): void {
    this.rebuild();
  }

  onTick(): void {
    this.rebuild();
  }

  private rebuild(): void {
    const buf = this.screenBuffer.buffer();
    const result: TermSpan[][] = [];
    for (let y = 0; y < this.screenBuffer.rows; y++) {
      result.push(this.buildRow(y, buf[y]));
    }
    this.rowSpans = result;
  }

  private buildRow(y: number, row: Cell[]): TermSpan[] {
    const t = this.theme;
    const hasCursor: boolean = this.screenBuffer.cursorVisible && this.screenBuffer.cursorY === y;
    const cx: number = this.screenBuffer.cursorX;
    const spans: TermSpan[] = [];
    let x = 0;

    while (x < this.screenBuffer.cols) {
      const c: Cell = row[x];
      if (c.width === 0) { x++; continue; }
      const isCursor: boolean = hasCursor && x === cx;

      // Find end of same-style run; always break at cursor boundary.
      let end: number = x + 1;
      if (!isCursor) {
        while (end < this.screenBuffer.cols) {
          if (hasCursor && end === cx) break;
          const cn: Cell = row[end];
          if (cn.width === 0) { end++; continue; }
          if (!cn.attrs.equals(c.attrs)) break;
          end++;
        }
      }

      // Collect text for this run.
      let text = '';
      for (let i = x; i < end; i++) {
        if (row[i].width === 0) continue;
        text += row[i].ch === '' ? ' ' : row[i].ch;
      }

      // Resolve colors.
      let fg: string;
      let bg: string;
      if (isCursor) {
        fg = t.cursorTextColor;
        bg = t.cursor;
      } else {
        fg = t.resolveColor(c.attrs.fg, true);
        bg = t.resolveColor(c.attrs.bg, false);
        if (c.attrs.reverse) { const tmp: string = fg; fg = bg; bg = tmp; }
        if (c.attrs.hidden) fg = bg;
      }

      const span = new TermSpan();
      span.text = text;
      span.fg = fg;
      span.bg = bg;
      span.bold = c.attrs.bold;
      span.italic = c.attrs.italic;
      span.underline = c.attrs.underline;
      span.strikethrough = c.attrs.strikethrough;
      spans.push(span);
      x = end;
    }

    // Ensure at least one span so the row has height.
    if (spans.length === 0) {
      const empty = new TermSpan();
      empty.text = ' ';
      empty.fg = t.foreground;
      empty.bg = t.background;
      spans.push(empty);
    }
    return spans;
  }

  private spanDecorationType(span: TermSpan): TextDecorationType {
    if (span.underline) return TextDecorationType.Underline;
    if (span.strikethrough) return TextDecorationType.LineThrough;
    return TextDecorationType.None;
  }

  build() {
    Column() {
      ForEach(this.rowSpans, (spans: TermSpan[], rowIdx?: number) => {
        Row() {
          ForEach(spans, (span: TermSpan, spanIdx?: number) => {
            Text(span.text)
              .fontFamily(span.bold ? this.theme.fontFamilyBold : this.theme.fontFamily)
              .fontSize(this.theme.fontSize)
              .fontColor(span.fg)
              .backgroundColor(span.bg)
              .fontStyle(span.italic ? FontStyle.Italic : FontStyle.Normal)
              .decoration({ type: this.spanDecorationType(span), color: span.fg })
              .lineHeight(this.theme.cellHeight)
              .padding(0)
              .margin(0)
          }, (_s: TermSpan, si?: number): string => `s${si !== undefined ? si : 0}`)
        }
        .width('100%')
        .height(this.theme.cellHeight)
        .clip(true)
      }, (_r: TermSpan[], ri?: number): string => {
        const i: number = ri !== undefined ? ri : 0;
        return `r${i}t${this.tick}`;
      })
    }
    .width('100%')
    .backgroundColor(this.theme.background)
    .padding(this.theme.padding)
    .clip(true)
  }
}
