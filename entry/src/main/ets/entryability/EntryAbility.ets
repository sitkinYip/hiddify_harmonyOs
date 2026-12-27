/*
 * Copyright (c) 2026 Huawei Device Co., Ltd.
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

// Modified by the HarmonyOS port to handle subscription imports, window insets and VPN shutdown.

import { AbilityConstant, Configuration, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { stopVpnOnExit } from '../vpn/VpnChannel';
import { CatalogStore } from '../settings/AppCatalog';
import { receiveProfileWant } from '../profiles/ProfileInputs';
import { receiveSystemAction } from '../switchform/SystemActions';
import { cardCommand, desktopSession } from '../switchform/DesktopSession';
import { rpc } from '@kit.IPCKit';

class CardReply implements rpc.Parcelable {
  marshalling(data: rpc.MessageSequence): boolean {
    try {
      data.writeInt(1);
      return true;
    } catch {
      return false;
    }
  }

  unmarshalling(data: rpc.MessageSequence): boolean {
    try {
      return data.readInt() === 1;
    } catch {
      return false;
    }
  }
}

export default class EntryAbility extends UIAbility {
  private mainWindow?: window.Window;
  private readonly keyboardChanged = (height: number): void => {
    const ui = this.mainWindow?.getUIContext();
    AppStorage.setOrCreate<number>('hdyKeyboard', ui && height > 0 ? ui.px2vp(height) : 0);
  };

  private readonly updateInsets = (): void => {
    const main = this.mainWindow;
    if (!main) {
      return;
    }
    try {
      const ui = main.getUIContext();
      const bars = main.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const cutout = main.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT);
      const nav = main.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      AppStorage.setOrCreate<number>('hdyTop', ui.px2vp(Math.max(bars.topRect.height, cutout.topRect.height)));
      AppStorage.setOrCreate<number>('hdyBottom',
        ui.px2vp(Math.max(nav.bottomRect.height, cutout.bottomRect.height, bars.bottomRect.height)));
      AppStorage.setOrCreate<number>('hdyLeft', ui.px2vp(Math.max(cutout.leftRect.width, bars.leftRect.width)));
      AppStorage.setOrCreate<number>('hdyRight', ui.px2vp(Math.max(cutout.rightRect.width, bars.rightRect.width)));
    } catch {
      hilog.warn(0, 'Hiddify', 'Unable to read window insets');
    }
  };

  private acceptWant(want: Want, launch: AbilityConstant.LaunchParam): void {
    desktopSession.cancelReturn();
    if (!receiveSystemAction(this.context, want, launch)) {
      receiveProfileWant(want);
    } else if (typeof want.parameters?.['hdyAction'] === 'string') {
      desktopSession.shortcut(want.parameters['hdyAction'] as string);
    } else if (typeof want.parameters?.['hdyNoticeStop'] === 'string' &&
      desktopSession.controller.noticeMatches(want.parameters['hdyNoticeStop'] as string)) {
      desktopSession.shortcut('disconnect');
    }
  }

  onCreate(want: Want, launch: AbilityConstant.LaunchParam): void {
    AppStorage.setOrCreate<number>('hdyLastExit', launch.lastExitReason);
    desktopSession.init(this.context);
    try {
      this.callee.on('hdySwitch', (data: rpc.MessageSequence): rpc.Parcelable => {
        let op = '';
        try {
          op = cardCommand(this.context, data.readString());
        } catch {
          return new CardReply();
        }
        if (op) {
          hilog.info(0, 'Hiddify', 'Card command %{public}s', op);
          desktopSession.call(op);
        } else {
          hilog.warn(0, 'Hiddify', 'Card command rejected');
        }
        return new CardReply();
      });
    } catch {
      hilog.warn(0, 'Hiddify', 'Card callback unavailable');
    }
    this.acceptWant(want, launch);
    try {
      this.context.getApplicationContext().setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
    } catch {
      hilog.warn(0, 'Hiddify', 'Unable to select system color mode');
    }
  }

  onNewWant(want: Want, launch: AbilityConstant.LaunchParam): void {
    this.acceptWant(want, launch);
  }

  async onWindowStageCreate(stage: window.WindowStage): Promise<void> {
    try {
      const main = stage.getMainWindowSync();
      await main.setWindowLayoutFullScreen(true);
      this.mainWindow = main;
      await this.styleBars(this.context.config);
    } catch {
      hilog.warn(0, 'Hiddify', 'Unable to set window layout');
    }
    // Consume a debug install's private staging file before an editor can
    // read it. Leave existing encrypted data untouched on ordinary starts.
    const catalog = new CatalogStore(this.context);
    try {
      if (await catalog.importPending()) {
        hilog.info(0, 'HdyCatalog', 'import ok');
      }
    } catch {
      hilog.warn(0, 'HdyCatalog', 'import failed');
    } finally {
      await catalog.close();
    }
    try {
      await stage.loadContent('pages/Index');
    } catch {
      hilog.error(0, 'Hiddify', 'Unable to load main page');
      return;
    }
    if (this.mainWindow) {
      this.updateInsets();
      try {
        this.mainWindow.on('avoidAreaChange', this.updateInsets);
        this.mainWindow.on('keyboardHeightChange', this.keyboardChanged);
      } catch {
        hilog.warn(0, 'Hiddify', 'Unable to observe window insets');
      }
    }
  }

  private async styleBars(config: Configuration): Promise<void> {
    const dark = config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    AppStorage.setOrCreate<boolean>('hdyDark', dark);
    const foreground = dark ? '#FFFFFFFF' : '#FF1B1B21';
    try {
      await this.mainWindow?.setWindowSystemBarProperties({
        statusBarColor: '#00000000',
        navigationBarColor: '#00000000',
        statusBarContentColor: foreground,
        navigationBarContentColor: foreground
      });
    } catch {
      hilog.warn(0, 'Hiddify', 'Unable to style system bars');
    }
  }

  onConfigurationUpdate(config: Configuration): void {
    this.styleBars(config);
    this.updateInsets();
  }

  onForeground(): void {
    desktopSession.foreground(true);
    AppStorage.setOrCreate<boolean>('hdyVisible', true);
  }

  onBackground(): void {
    desktopSession.foreground(false);
    AppStorage.setOrCreate<boolean>('hdyVisible', false);
  }

  onWindowStageDestroy(): void {
    try {
      this.mainWindow?.off('avoidAreaChange', this.updateInsets);
      this.mainWindow?.off('keyboardHeightChange', this.keyboardChanged);
    } catch {
      hilog.warn(0, 'Hiddify', 'Window already detached');
    }
    this.mainWindow = undefined;
    this.keyboardChanged(0);
  }

  onDestroy(): void {
    hilog.info(0, 'Hiddify', 'VPN owner UI destroyed');
    stopVpnOnExit(this.context);
    desktopSession.destroy();
    try {
      this.callee.off('hdySwitch');
    } catch {
      hilog.warn(0, 'Hiddify', 'Card callback already detached');
    }
  }
}
