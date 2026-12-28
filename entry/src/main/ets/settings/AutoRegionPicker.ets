import { HdyNodeIcon } from '../components/HdyNodeIcon';
import { FlagInfo } from '../profiles/NodeDiagnostics';
import { RegionChoice, regionChoices, searchRegions } from './AutoRegions';

class RegionRows implements IDataSource {
  private items: RegionChoice[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.items.length;
  }

  getData(index: number): RegionChoice {
    return this.items[index];
  }

  replace(items: RegionChoice[]): void {
    this.items = items;
    this.listeners.forEach((listener: DataChangeListener): void => listener.onDataReloaded());
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    this.listeners.push(listener);
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    this.listeners = this.listeners.filter((item: DataChangeListener): boolean => item !== listener);
  }
}

@Component
export struct HdyAutoRegionPicker {
  @Prop english: boolean;
  @Prop initial: string[];
  @Prop nodes: string[];
  @Prop flags: FlagInfo[];
  @Prop excluded: number[];
  onDone: (codes: string[]) => void = (_codes: string[]): void => {};
  @State private selected: string[] = [];
  @State private query: string = '';
  @State private empty: boolean = false;
  private readonly rows: RegionRows = new RegionRows();
  private readonly scroller: Scroller = new Scroller();
  private choices: RegionChoice[] = [];

  aboutToAppear(): void {
    this.selected = this.initial.slice();
    this.choices = regionChoices(this.nodes, this.flags, this.selected, this.english, this.excluded);
    this.rows.replace(this.choices);
  }

  private search(query: string): void {
    this.query = query;
    const matches = searchRegions(this.choices, query);
    this.rows.replace(matches);
    this.empty = !matches.length;
    if (!this.empty) {
      this.scroller.scrollToIndex(0);
    }
  }

  private toggle(code: string): void {
    this.selected = this.selected.includes(code) ?
      this.selected.filter((item: string): boolean => item !== code) : this.selected.concat(code);
  }

  private countText(count: number): string {
    return this.english ? count + (count === 1 ? ' node' : ' nodes') : count + ' 个节点';
  }

  @Builder
  region(item: RegionChoice, index: number) {
    Column() {
      if (!index || (!!item.count !== !!this.rows.getData(index - 1)?.count)) {
        Text(item.count ? (this.english ? 'Current subscription' : '当前订阅') :
          (this.english ? 'Other regions' : '其他地区'))
          .fontSize(14).fontColor($r('app.color.ui_accent')).padding({ top: 14, bottom: 6 })
      }
      Row({ space: 10 }) {
        HdyNodeIcon({ label: item.code, server: item.code, exit: item.code, diameter: 26 })
        Text(item.name).layoutWeight(1).fontSize(16).fontColor($r('app.color.ui_text'))
        if (item.count > 0) {
          Text(this.countText(item.count)).fontSize(13).fontColor($r('app.color.ui_secondary'))
        }
        Text(item.code).fontSize(13).fontColor($r('app.color.ui_secondary'))
        Checkbox().select(this.selected.includes(item.code)).selectedColor($r('app.color.ui_accent'))
          .accessibilityLevel('no').focusable(false).hitTestBehavior(HitTestMode.None)
      }.width('100%').constraintSize({ minHeight: 52 }).padding({ top: 4, bottom: 4 })
      .id('hdy-auto-region-' + item.code)
      .accessibilityText(item.name + ', ' + this.countText(item.count) +
        (this.selected.includes(item.code) ? (this.english ? ', selected' : '，已选') : ''))
      .onClick((): void => this.toggle(item.code))
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  build() {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Text(this.english ? 'Regions' : '限定地区').fontSize(20).fontWeight(FontWeight.Medium)
          .layoutWeight(1).fontColor($r('app.color.ui_text'))
        Button(this.english ? 'Clear' : '清空').id('hdy-auto-regions-clear').height(44).fontSize(15)
          .enabled(this.selected.length > 0).backgroundColor(Color.Transparent).fontColor($r('app.color.ui_accent'))
          .onClick((): void => { this.selected = []; })
        Button(this.english ? 'Done' : '完成').id('hdy-auto-regions-done').height(44).fontSize(15)
          .backgroundColor($r('app.color.ui_container')).fontColor($r('app.color.ui_accent'))
          .onClick((): void => this.onDone(this.selected.slice()))
      }.width('100%').constraintSize({ minHeight: 48 })
      Search({ value: this.query, placeholder: this.english ? 'Region or code' : '搜索地区或代码' })
        .id('hdy-auto-regions-search').height(46).width('100%').backgroundColor($r('app.color.ui_surface'))
        .fontColor($r('app.color.ui_text')).onChange((value: string): void => this.search(value))
      Text(this.english ? 'Uses known exits, then node names or flags. No new lookups.' :
        '优先用已测出口，其次看节点名和国旗。不会主动查询。')
        .fontSize(13).fontColor($r('app.color.ui_secondary'))
      List({ scroller: this.scroller }) {
        if (this.empty) {
          ListItem() {
            Text(this.english ? 'No matching regions' : '没有匹配的地区')
              .fontColor($r('app.color.ui_secondary')).padding({ top: 16 })
          }
        } else {
          LazyForEach(this.rows, (item: RegionChoice, index: number) => {
            ListItem() {
              this.region(item, index)
            }
          }, (item: RegionChoice, index: number): string => item.code + '-' + index)
        }
      }.id('hdy-auto-regions-list').layoutWeight(1).width('100%').cachedCount(4).scrollBar(BarState.Off)
      Text(this.selected.length ? (this.english ? this.selected.length + ' selected' :
        '已选 ' + this.selected.length + ' 个地区') : (this.english ? 'Any region' : '不限地区'))
        .fontSize(14).fontColor($r('app.color.ui_accent')).width('100%').textAlign(TextAlign.Center)
    }.height('100%').width('100%').padding({ top: 12, left: 20, right: 20, bottom: 16 })
    .alignItems(HorizontalAlign.Start)
  }
}
