import window from '@ohos.window';
import { display } from '@kit.ArkUI';
import { ContextHolder } from '../common/ContextHolder';
import { appState } from '../entryability/AppState';
import { playerAnim, PlayerExpandAnimController } from './PlayerExpandAnim';

@ObservedV2
class ScreenInfo{
  // 系统原始上报的状态栏避让高度（vp）；超宽横屏归零前先存此值，转回竖屏时恢复
  private rawTopRect: number = 0;
  // 主窗口引用：判定超宽横屏时实时读取窗口矩形，避免 windowSizeChange 事件回调里的中间态尺寸
  private mainWindow: window.Window | null = null;

  /** 应用顶部避让：超宽横屏（手机横屏/车机屏）系统不绘制状态栏，归零避免顶部大片空白；
   *  车机模拟器会以子窗口承载（窗口宽高比可能不足阈值），故用窗口 + 物理屏双宽高比判定；
   *  其余形态（竖屏/平板/折叠屏宽幅态）保持系统原始避让 */
  private applyTopAvoid(): void {
    const ui = ContextHolder.getUiContext();
    let w = appState.screenWidth;
    let h = appState.screenHeight;
    if (this.mainWindow !== null) {
      try {
        const rect = this.mainWindow.getWindowProperties().windowRect;
        w = ui.px2vp(rect.width);
        h = ui.px2vp(rect.height);
      } catch (e) {
        // 窗口未就绪时回退缓存的窗口尺寸
      }
    }
    let dw = w;
    let dh = h;
    try {
      const d = display.getDefaultDisplaySync();
      dw = ui.px2vp(d.width);
      dh = ui.px2vp(d.height);
    } catch (e) {
      // 取不到物理屏尺寸时退回窗口尺寸
    }
    const ultraWide = (w > h && h > 0 && w / h >= 2.05) || (dw > dh && dh > 0 && dw / dh >= 2.05);
    appState.ultraWideLandscape = ultraWide;
    appState.topRect = ultraWide ? 0 : this.rawTopRect;
    console.info('屏幕信息 #applyTopAvoid: 窗口 ' + w + 'x' + h + '，物理屏 ' + dw + 'x' + dh +
      '，超宽横屏=' + ultraWide + '，topRect=' + appState.topRect + 'vp');
  }

  async info(windowStage: window.WindowStage){
    try {
      if (windowStage) {
        const win = await windowStage.getMainWindow();
        const windowClass: window.Window = windowStage.getMainWindowSync();
        this.mainWindow = windowClass;
        await windowClass.setWindowLayoutFullScreen(true);
        // PC/平板自由窗口：隐藏系统标题栏，页面扩展至标题栏区域，右上角仅保留系统三键（下沉到页面内），
        // 与 PcTitleBar 合并为一条横栏；读取三键区宽度供 PcTitleBar 右侧避让
        try {
          windowClass.setWindowDecorVisible(false);
        } catch (e) {
          // 手机/全屏等无标题栏形态不支持（801），忽略
        }
        try {
          const buttonRect = windowClass.getTitleButtonRect();
          appState.decorButtonWidth = buttonRect.right + buttonRect.width;
        } catch (e) {
          appState.decorButtonWidth = 0;
        }
        try {
          windowClass.on('windowTitleButtonRectChange', (rect: window.TitleButtonRect) => {
            appState.decorButtonWidth = rect.right + rect.width;
          });
        } catch (e) {
          // 不支持窗口三键区的设备忽略
        }
        if (win) {
          this.rawTopRect = ContextHolder.getUiContext().px2vp(win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM).topRect.height)
          appState.bottomRect = ContextHolder.getUiContext().px2vp(win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR).bottomRect.height)
          console.info('屏幕信息 #状态栏避让高度(原始)：', this.rawTopRect + 'vp', '#导航栏避让高度：', appState.bottomRect + 'vp');
        }

        windowClass.on('avoidAreaChange', (data) => {
          if (data.type === window.AvoidAreaType.TYPE_SYSTEM) {
            this.rawTopRect = ContextHolder.getUiContext().px2vp(data.area.topRect.height)
            this.applyTopAvoid();
          } else if (data.type === window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR) {
            appState.bottomRect = ContextHolder.getUiContext().px2vp(data.area.bottomRect.height)
          }
          console.info('屏幕信息 #状态栏避让高度：', appState.topRect + 'vp', '#导航栏避让高度：', appState.bottomRect + 'vp');
        });

        /* 断点获取 */
        windowStage.getMainWindow().then((data: window.Window) => {
          const uiContext = data.getUIContext()
          // 物理屏宽度（vp）：与窗口宽度差值判定是否以自由窗口方式运行
          const d = display.getDefaultDisplaySync()
          appState.displayWidth = uiContext.px2vp(d.width)
          // 获取窗口断点
          appState.WidthBp = uiContext.getWindowWidthBreakpoint()
          appState.HeightBp = uiContext.getWindowHeightBreakpoint()
          const rect = data.getWindowProperties().windowRect
          appState.screenWidth = uiContext.px2vp(rect.width)
          appState.screenHeight = uiContext.px2vp(rect.height)
          // 尺寸就绪后再应用顶部避让（applyTopAvoid 依赖宽高比判定）
          this.applyTopAvoid();
          // 播放页覆盖层初始基准用窗口尺寸（自由窗口模式下 display 为物理屏，两者不相等）
          playerAnim.screenWidth = appState.screenWidth
          playerAnim.screenHeight = appState.screenHeight
          const initOffset = appState.screenHeight + 100
          if (playerAnim.pageTranslateY === playerAnim.collapsedOffset) {
            playerAnim.pageTranslateY = initOffset
          }
          playerAnim.collapsedOffset = initOffset
          // 监听屏幕改变
          data.on('windowSizeChange', async (data) => {
            // 获取窗口断点
            appState.WidthBp = uiContext.getWindowWidthBreakpoint()
            appState.HeightBp = uiContext.getWindowHeightBreakpoint()
            // 窗口 vp 尺寸（旋转/分屏/折叠时更新，供断点布局计算）
            appState.screenWidth = uiContext.px2vp(data.width)
            appState.screenHeight = uiContext.px2vp(data.height)
            // 旋转先改尺寸后改避让区：此处先按新宽高比重算顶部避让，避免竖↔横切换残留
            this.applyTopAvoid();
            // 播放页覆盖层常驻 Index 顶层：同步屏幕尺寸与收起偏移，避免旋转后收起位置失效
            playerAnim.screenWidth = appState.screenWidth
            playerAnim.screenHeight = appState.screenHeight
            const newOffset = appState.screenHeight + 100
            if (playerAnim.pageTranslateY === playerAnim.collapsedOffset) {
              playerAnim.pageTranslateY = newOffset
            }
            playerAnim.collapsedOffset = newOffset
            // 展开静止态：重测一镜到底几何并对齐新窗口尺寸，防止收起/拖拽用过期坐标
            PlayerExpandAnimController.refreshIfExpanded()
            console.info(`#屏幕信息: 横断点：${appState.WidthBp}， 竖断点：${appState.HeightBp}`)

          })
        }).catch((err: BusinessError) => {
          console.error(`Failed to obtain the main window. Cause code: ${err.code}, message: ${err.message}`);
        })
      }
    } catch (error) {
      // TODO: Implement error handling.
    }
  }
}

export const screenInfo: ScreenInfo = new ScreenInfo()