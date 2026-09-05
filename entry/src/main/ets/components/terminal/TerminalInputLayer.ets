import {
  TAB, ESC,
  ctrl,
  arrowUp, arrowDown, arrowLeft, arrowRight,
  home, end, pageUp, pageDown,
  deleteKey,
  utf8Encode,
} from '../../core/terminal/KeyMap';

// 2-row modifier bar matching reference terminal layout + collapsible overflow row.
// Row 1: /  -  :  *  |  HOME  ↑  END  PGUP  DEL
// Row 2: ESC  TAB  ^C  ^D  ^Z  ←  ↓  →  PGDN  ···
// Row 3 (toggled by ···): ^L  ^A  ^E  ^R  ^U  ^W  ~  \  '  "

@Component
export struct TerminalInputLayer {
  send: (bytes: Uint8Array) => void = (_b: Uint8Array): void => {};
  getAppCursorKeys: () => boolean = (): boolean => false;

  @State private showMore: boolean = false;

  build() {
    Column({ space: 3 }) {
      // Row 1: punctuation + navigation
      Row() {
        this.modBtn('/',    (): void => this.send(utf8Encode('/')))
        this.modBtn('-',    (): void => this.send(utf8Encode('-')))
        this.modBtn(':',    (): void => this.send(utf8Encode(':')))
        this.modBtn('*',    (): void => this.send(utf8Encode('*')))
        this.modBtn('|',    (): void => this.send(utf8Encode('|')))
        this.modBtn('HOME', (): void => this.send(home(this.getAppCursorKeys())))
        this.modBtn('↑',    (): void => this.send(arrowUp(this.getAppCursorKeys())))
        this.modBtn('END',  (): void => this.send(end(this.getAppCursorKeys())))
        this.modBtn('PGUP', (): void => this.send(pageUp()))
        this.modBtn('DEL',  (): void => this.send(deleteKey()))
      }
      .width('100%')

      // Row 2: control keys + arrows + overflow toggle
      Row() {
        this.modBtn('ESC',  (): void => this.send(ESC))
        this.modBtn('TAB',  (): void => this.send(TAB))
        this.modBtn('^C',   (): void => this.send(ctrl('c')))
        this.modBtn('^D',   (): void => this.send(ctrl('d')))
        this.modBtn('^Z',   (): void => this.send(ctrl('z')))
        this.modBtn('←',    (): void => this.send(arrowLeft(this.getAppCursorKeys())))
        this.modBtn('↓',    (): void => this.send(arrowDown(this.getAppCursorKeys())))
        this.modBtn('→',    (): void => this.send(arrowRight(this.getAppCursorKeys())))
        this.modBtn('PGDN', (): void => this.send(pageDown()))
        this.moreBtn()
      }
      .width('100%')

      // Row 3: overflow (toggled by ···)
      if (this.showMore) {
        Row() {
          this.modBtn('^L', (): void => this.send(ctrl('l')))
          this.modBtn('^A', (): void => this.send(ctrl('a')))
          this.modBtn('^E', (): void => this.send(ctrl('e')))
          this.modBtn('^R', (): void => this.send(ctrl('r')))
          this.modBtn('^U', (): void => this.send(ctrl('u')))
          this.modBtn('^W', (): void => this.send(ctrl('w')))
          this.modBtn('~',  (): void => this.send(utf8Encode('~')))
          this.modBtn('\\', (): void => this.send(utf8Encode('\\')))
          this.modBtn("'",  (): void => this.send(utf8Encode("'")))
          this.modBtn('"',  (): void => this.send(utf8Encode('"')))
        }
        .width('100%')
      }

    }
    .width('100%')
  }

  @Builder
  private modBtn(label: string, action: () => void) {
    Button(label)
      .fontSize(11)
      .height(30)
      .layoutWeight(1)
      .margin({ left: 1, right: 1 })
      .padding(0)
      .backgroundColor('#2a2a2a')
      .fontColor('#d0d0d0')
      .borderRadius(4)
      .onClick(action)
  }

  @Builder
  private moreBtn() {
    Button(this.showMore ? '✕' : '···')
      .fontSize(11)
      .height(30)
      .layoutWeight(1)
      .margin({ left: 1, right: 1 })
      .padding(0)
      .backgroundColor(this.showMore ? '#555555' : '#2a2a2a')
      .fontColor('#d0d0d0')
      .borderRadius(4)
      .onClick(() => { this.showMore = !this.showMore; })
  }

}
