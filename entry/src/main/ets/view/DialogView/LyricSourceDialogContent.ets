import { DialogManager } from '../../utils/DialogUtils';

/** 「选择歌词音源」弹窗内容：Select 下拉选择音源插件 + 自动填入且可手动修改的歌名/歌手 */
@ComponentV2
export struct LyricSourceDialogContent {
  @Local options: Array<SelectOption> = [];
  @Local selectedIndex: number = 0;
  @Local selectedName: string = '';
  @Local searchTitle: string = '';
  @Local searchArtist: string = '';

  aboutToAppear(): void {
    const opts: Array<SelectOption> = [];
    for (const name of DialogManager.lyricSourceOptions) {
      opts.push({ value: name });
    }
    this.options = opts;
    this.selectedIndex = DialogManager.lyricSourceIndex;
    this.selectedName = DialogManager.lyricSourceOptions[DialogManager.lyricSourceIndex] ?? '';
    this.searchTitle = DialogManager.lyricSourceTitle;
    this.searchArtist = DialogManager.lyricSourceArtist;
  }

  build() {
    Column({ space: 12 }) {
      Text('选择用于搜索歌词的音源插件')
        .fontSize(13)
        .fontColor($r('sys.color.font_secondary'))
      Select(this.options)
        .selected(this.selectedIndex)
        .value(this.selectedName)
        .font({ size: 15 })
        .fontColor($r('sys.color.font_primary'))
        .selectedOptionFont({ size: 16, weight: FontWeight.Medium })
        .optionFont({ size: 15 })
        .onSelect((index: number, _text?: string) => {
          this.selectedIndex = index;
          this.selectedName = DialogManager.lyricSourceOptions[index] ?? '';
          DialogManager.lyricSourceIndex = index;
        })
        .width('100%')
      Text('歌名（自动填入当前歌曲，可修改）')
        .fontSize(13)
        .fontColor($r('sys.color.font_secondary'))
        .width('100%')
      TextInput({ text: this.searchTitle, placeholder: '请输入歌名' })
        .width('100%')
        .height(44)
        .fontSize(14)
        .fontColor($r('sys.color.font_primary'))
        .placeholderColor($r('sys.color.font_tertiary'))
        .backgroundColor($r('sys.color.comp_background_tertiary'))
        .borderRadius(10)
        .onChange((v: string): void => {
          this.searchTitle = v;
          DialogManager.lyricSourceTitle = v;
        })
      Text('歌手')
        .fontSize(13)
        .fontColor($r('sys.color.font_secondary'))
        .width('100%')
      TextInput({ text: this.searchArtist, placeholder: '请输入歌手' })
        .width('100%')
        .height(44)
        .fontSize(14)
        .fontColor($r('sys.color.font_primary'))
        .placeholderColor($r('sys.color.font_tertiary'))
        .backgroundColor($r('sys.color.comp_background_tertiary'))
        .borderRadius(10)
        .onChange((v: string): void => {
          this.searchArtist = v;
          DialogManager.lyricSourceArtist = v;
        })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
