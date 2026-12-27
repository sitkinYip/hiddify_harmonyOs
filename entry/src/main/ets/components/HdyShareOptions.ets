import { uiMaterial } from '@kit.ArkUI';
import { HdyChoice } from '../settings/SettingsWidgets';
import { miniCarrier, protectCommand, ShareSpec, smsParts, validRecipient } from '../profiles/ProfileProtection';
import { nodeMaterial } from './Material';

const METHODS: string[] = ['plain', 'letters', 'mini', 'compact', 'sentence', 'stealth', 'zwc', 'compressed'];
const TITLES: string[] = ['原文', '字母', '短码', '紧凑', '句子', '相似字', '零宽字符', '压缩'];

@Component
export struct HdyShareOptions {
  @Prop @Watch('sourceChanged') content: string;
  @Prop sealedOnly: boolean = false;
  onResult: (value: string, shorter?: string) => void = (_value: string): void => {};
  @State private lock: string = 'none';
  @State private receiver: string = 'device';
  @State private receiverKey: string = '';
  @State private opening: string = 'any';
  @State private openPassword: string = '';
  @State private deviceId: string = '';
  @State private revealPassword: string = '';
  @State private method: string = 'letters';
  @State private lang: string = 'zh';
  @State private before: string = '';
  @State private after: string = '';
  @State private carrier: string = '';
  @State private lengths: Record<string, number> = {};
  @State private errorText: string = '';
  @State private count: string = '';
  @State private allowFields: boolean = false;
  private readonly surface: uiMaterial.Material | undefined = nodeMaterial();
  private timer: number = -1;
  private generation: number = 0;

  aboutToAppear(): void {
    this.sourceChanged();
  }

  aboutToDisappear(): void {
    ++this.generation;
    clearTimeout(this.timer);
    this.revealPassword = '';
    this.openPassword = '';
    this.deviceId = '';
    this.receiverKey = '';
  }

  private sourceChanged(): void {
    this.allowFields = false;
    if (!this.sealedOnly && this.content.trimStart().startsWith('{')) {
      try {
        JSON.parse(this.content);
        this.allowFields = true;
      } catch {
        this.allowFields = false;
      }
    }
    if (!this.allowFields && this.lock === 'fields') {
      this.lock = 'full';
    }
    this.schedule();
  }

  private schedule(typing: boolean = false): void {
    const ticket = ++this.generation;
    clearTimeout(this.timer);
    // Invalidate the preview synchronously. A pending password change must
    // not leave the old, less restricted QR, clipboard or file available.
    this.onResult('');
    this.count = '';
    this.errorText = '';
    this.lengths = {};
    this.timer = setTimeout((): void => { this.encode(ticket); }, typing ? 350 : 0);
  }

  private async encode(ticket: number): Promise<void> {
    if (!this.sealedOnly && this.opening === 'any' && this.lock === 'none' && this.method === 'plain') {
      this.errorText = '此组合将直接显示原文，请选择保护方式或使用直接分享';
      return;
    }
    const receiver = this.receiver === 'custom' ? this.receiverKey.trim() : this.receiver;
    if (!validRecipient(receiver) || (this.receiver === 'custom' && receiver.length < 43)) {
      this.errorText = '请填写接收方的配置公钥';
      return;
    }
    const secret = this.opening === 'deviceId' ? this.deviceId.trim() :
      this.opening === 'password' ? this.openPassword : '';
    if (this.opening !== 'any' && !secret) {
      this.errorText = this.opening === 'deviceId' ? '请填写接收方的设备标识' : '请填写打开密码';
      return;
    }
    const spec: ShareSpec = {
      mode: this.lock === 'none' ? '' : this.lock,
      password: this.lock === 'none' ? '' : this.revealPassword,
      openingKind: this.opening === 'deviceId' ? 'device' : this.opening === 'password' ? 'password' : '',
      opening: secret, recipient: receiver, lang: this.lang,
      method: this.method === 'plain' ? '' : this.method,
      carrier: this.method === 'mini' ? miniCarrier(this.before, this.after) :
        ['zwc', 'stealth'].includes(this.method) ? this.carrier : ''
    };
    try {
      const result = await protectCommand('profileEncode', this.content, spec);
      if (ticket !== this.generation) {
        return;
      }
      const text = result.text ?? '';
      this.lengths = result.lengths ?? {};
      const length = this.lengths[this.method] ?? text.length;
      this.count = length + ' 字符' + (text.length <= 16384 ? ' · ' + smsParts(text) + ' 条短信' : '');
      // The alternate QR is produced with exactly the same recipient, locks
      // and opening restriction. Never substitute the original clear text.
      let shorter = '';
      if (this.method !== 'compressed' && text.length > 650 && (this.lengths['compressed'] ?? 2049) <= 2048) {
        spec.method = 'compressed';
        spec.carrier = '';
        try {
          const compressed = await protectCommand('profileEncode', this.content, spec);
          shorter = compressed.text ?? '';
        } catch {
          // The selected representation can still be copied or sent as a file.
        }
      }
      if (ticket === this.generation) {
        this.onResult(text, shorter);
      }
    } catch (reason) {
      if (ticket === this.generation) {
        this.errorText = (reason as Error).message;
      }
    }
  }

  private measure(key: string): string {
    const n = this.lengths[key];
    if (!n) {
      return '';
    }
    if (key === 'compressed' && n >= this.lengths['plain']) {
      return '未缩短';
    }
    return key !== 'plain' && n > this.lengths['letters'] * 4 ? '较长' : String(n);
  }

  @Builder
  heading(title: string) {
    Text(title).fontSize(16).fontWeight(FontWeight.Medium).fontColor($r('app.color.ui_text'))
      .margin({ top: 4, left: 4 }).alignSelf(ItemAlign.Start)
  }

  @Builder
  field(key: string, title: string, current: string, hidden: boolean) {
    TextInput({ text: current, placeholder: title })
      .id('hdy-share-' + key)
      .width('100%').height(48).fontSize(15)
      .type(hidden ? InputType.Password : InputType.Normal)
      .enableAutoFill(false)
      .maxLength(key === 'deviceId' ? 256 : 1024)
      .backgroundColor($r('app.color.ui_surface'))
      .onChange((value: string): void => {
        switch (key) {
          case 'receiver': this.receiverKey = value; break;
          case 'reveal': this.revealPassword = value; break;
          case 'open': this.openPassword = value; break;
          case 'deviceId': this.deviceId = value; break;
          case 'before': this.before = value; break;
          case 'after': this.after = value; break;
          case 'carrier': this.carrier = value; break;
        }
        this.schedule(true);
      })
  }

  @Builder
  encoding() {
    this.heading('文本编码')
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach(METHODS, (key: string, index: number) => {
        Button({ type: ButtonType.Normal }) {
          Column({ space: 3 }) {
            Text(TITLES[index]).fontSize(14).minFontSize(11).maxFontSize(14).maxLines(1)
              .fontColor(this.method === key ? $r('app.color.ui_accent') : $r('app.color.ui_text'))
            if (this.measure(key)) {
              Text(this.measure(key)).fontSize(12).fontColor($r('app.color.ui_secondary'))
            }
          }
        }
        .id('hdy-encoding-' + key)
        .width('23%').height(58).margin('1%').padding(2).borderRadius(16)
        .backgroundColor(this.method === key ? $r('app.color.ui_container') : $r('app.color.ui_surface'))
        .systemMaterial(this.method === key ? this.surface : undefined)
        .animation({ duration: 180, curve: Curve.EaseOut })
        .onClick((): void => {
          if (this.method !== key) {
            this.method = key;
            this.schedule();
          }
        })
      }, (key: string): string => key)
    }.width('100%')
    if (this.method !== 'compressed' && this.method !== 'plain') {
      HdyChoice({ options: ['zh', 'en', 'fa', 'ru'], labels: ['中文', 'EN', 'فارسی', 'RU'], choice: this.lang,
        onPick: (key: string): void => {
          this.lang = key;
          this.schedule();
        } })
      if (this.method === 'mini') {
        this.field('before', '短码前的文字', this.before, false)
        this.field('after', '短码后的文字', this.after, false)
      } else if (this.method === 'zwc' || this.method === 'stealth') {
        this.field('carrier', '载体文字（可选）', this.carrier, false)
      }
    }
  }

  build() {
    Column({ space: 10 }) {
      if (!this.sealedOnly) {
        this.heading('配置保护')
        HdyChoice({ options: this.allowFields ? ['none', 'fields', 'full'] : ['none', 'full'],
          labels: this.allowFields ? ['不加密', '敏感字段', '整份配置'] : ['不加密', '整份加密'],
          choice: this.lock, onPick: (key: string): void => {
            this.lock = key;
            this.schedule();
          } })
        if (this.lock !== 'none') {
          this.field('reveal', '解密密码（可选）', this.revealPassword, true)
          Text('持有解密密码的人可以查看配置原文。')
            .fontSize(13).fontColor($r('app.color.ui_secondary')).alignSelf(ItemAlign.Start)
        }
      }
      this.heading('接收方')
      HdyChoice({ options: ['device', 'custom', 'official'], labels: ['本机', '指定公钥', '官方应用'],
        choice: this.receiver, onPick: (key: string): void => {
          this.receiver = key;
          this.schedule();
        } })
      if (this.receiver === 'custom') {
        this.field('receiver', '接收方的配置加密公钥', this.receiverKey, false)
      } else if (this.receiver === 'official') {
        Text('使用官方应用公钥加密后，鸿蒙版无法直接打开。')
          .fontSize(13).fontColor($r('app.color.ui_secondary')).alignSelf(ItemAlign.Start)
      } else if (!this.sealedOnly) {
        Text('本机公钥仅适用于当前安装。发给他人时，请选择对方的公钥。')
          .fontSize(13).fontColor($r('app.color.ui_secondary')).alignSelf(ItemAlign.Start)
      }
      this.heading('打开方式')
      HdyChoice({ options: ['any', 'deviceId', 'password'], labels: ['无需密码', '设备标识', '密码'],
        choice: this.opening, onPick: (key: string): void => {
          this.opening = key;
          this.schedule();
        } })
      if (this.opening === 'deviceId') {
        this.field('deviceId', '接收方设备标识（HWID）', this.deviceId, true)
        Text('知道此标识的人也可以把它当作打开密码。')
          .fontSize(13).fontColor($r('app.color.ui_secondary')).alignSelf(ItemAlign.Start)
      } else if (this.opening === 'password') {
        this.field('open', '打开密码', this.openPassword, true)
      }
      this.encoding()
      if (this.errorText) {
        Text(this.errorText).id('hdy-share-error').fontColor($r('app.color.ui_error')).fontSize(14)
      } else if (this.count) {
        Text(this.count).id('hdy-share-count').fontColor($r('app.color.ui_secondary')).fontSize(14)
      } else {
        LoadingProgress().color($r('app.color.ui_accent')).width(24).height(24)
      }
    }
    .width('100%').alignItems(HorizontalAlign.Start)
    .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: -8 })))
  }
}
