import { uiMaterial } from '@kit.ArkUI';
import { deviceInfo } from '@kit.BasicServicesKit';

// The API 26 x86_64 renderer corrupts the region behind floating sheets.
export const USE_FLAT_PANELS = deviceInfo.abiList.includes('x86_64');

export function nodeMaterial(): uiMaterial.Material | undefined {
  if (USE_FLAT_PANELS || !uiMaterial.isImmersiveMaterialSupported() ||
    uiMaterial.getMaterialInfo().state === uiMaterial.MaterialState.DISABLE ||
    uiMaterial.getGlobalMaterialLevel() === uiMaterial.MaterialLevel.SMOOTH) {
    return undefined;
  }
  return new uiMaterial.ImmersiveMaterial({
    style: uiMaterial.ImmersiveStyle.REGULAR,
    interactive: true,
    applyShadow: false,
    lightEffect: { color: $r('app.color.ui_accent') }
  });
}
