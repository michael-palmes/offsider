import type { ComponentType } from 'react';

import type { RouteId } from '../navigation';
import { AlertTestScreen } from './AlertTestScreen';
import { BatchLoginFlowScreen } from './BatchLoginFlowScreen';
import { BatchTestScreen } from './BatchTestScreen';
import { ButtonTestScreen } from './ButtonTestScreen';
import { CheckWidgetTestScreen } from './CheckWidgetTestScreen';
import { ChoiceTestScreen } from './ChoiceTestScreen';
import { CodeEntryTestScreen } from './CodeEntryTestScreen';
import { ContextMenuTestScreen } from './ContextMenuTestScreen';
import { ControlledSearchTestScreen } from './ControlledSearchTestScreen';
import { CoverContentTestScreen } from './CoverContentTestScreen';
import { CoverTestScreen } from './CoverTestScreen';
import { DrawerTestScreen } from './DrawerTestScreen';
import { EnvironmentTestScreen } from './EnvironmentTestScreen';
import { GesturePresetsScreen } from './GesturePresetsScreen';
import { HoldDragScreen } from './HoldDragScreen';
import { KeypadTestScreen } from './KeypadTestScreen';
import { KeyPressScreen } from './KeyPressScreen';
import { KeySequenceScreen } from './KeySequenceScreen';
import { LateDrawTestScreen } from './LateDrawTestScreen';
import { LiveChartTestScreen } from './LiveChartTestScreen';
import { LiveTickerTestScreen } from './LiveTickerTestScreen';
import { LongScrollTestScreen } from './LongScrollTestScreen';
import { GapTabsTestScreen } from './GapTabsTestScreen';
import { GoneMaskTestScreen } from './GoneMaskTestScreen';
import { MaskRuleTestScreen } from './MaskRuleTestScreen';
import { MaskSheetTestScreen } from './MaskSheetTestScreen';
import { ModalNavigationTestScreen } from './ModalNavigationTestScreen';
import { MultiTouchScreen } from './MultiTouchScreen';
import { OverlayTestScreen } from './OverlayTestScreen';
import { ParkedSheetTestScreen } from './ParkedSheetTestScreen';
import { PermissionStateTestScreen } from './PermissionStateTestScreen';
import { RowsTestScreen } from './RowsTestScreen';
import { SearchableTestScreen } from './SearchableTestScreen';
import { SheetTestScreen } from './SheetTestScreen';
import { SignUpScreen } from './SignUpScreen';
import { SliderValueTestScreen } from './SliderValueTestScreen';
import { SlideInTestScreen } from './SlideInTestScreen';
import { OwnCoverTestScreen } from './OwnCoverTestScreen';
import { PageOverTestScreen } from './PageOverTestScreen';
import { StackTestScreen } from './StackTestScreen';
import { StickyFooterTestScreen } from './StickyFooterTestScreen';
import { StorageTestScreen } from './StorageTestScreen';
import { StoryIntroTestScreen } from './StoryIntroTestScreen';
import { SwipeTestScreen } from './SwipeTestScreen';
import { SwitchTestScreen } from './SwitchTestScreen';
import { TabBarTestScreen } from './TabBarTestScreen';
import { TabViewTestScreen } from './TabViewTestScreen';
import { TapTestScreen } from './TapTestScreen';
import { TextInputScreen } from './TextInputScreen';
import { ToolbarPickerTestScreen } from './ToolbarPickerTestScreen';
import { TouchControlScreen } from './TouchControlScreen';
import { UserSwitchTestScreen } from './UserSwitchTestScreen';
import { WebChartTestScreen } from './WebChartTestScreen';

export const screens: Record<RouteId, ComponentType> = {
  'tap-test': TapTestScreen,
  'touch-control': TouchControlScreen,
  'swipe-test': SwipeTestScreen,
  'multi-touch': MultiTouchScreen,
  'hold-drag': HoldDragScreen,
  'gesture-presets': GesturePresetsScreen,
  'switch-test': SwitchTestScreen,
  'tab-view-test': TabViewTestScreen,
  'choice-test': ChoiceTestScreen,
  'text-input': TextInputScreen,
  'key-press': KeyPressScreen,
  'key-sequence': KeySequenceScreen,
  'controlled-search-test': ControlledSearchTestScreen,
  'keypad-test': KeypadTestScreen,
  'code-entry-test': CodeEntryTestScreen,
  'sign-up': SignUpScreen,
  'button-test': ButtonTestScreen,
  'batch-test': BatchTestScreen,
  'batch-login-flow': BatchLoginFlowScreen,
  'slider-value-test': SliderValueTestScreen,
  'searchable-test': SearchableTestScreen,
  'toolbar-picker-test': ToolbarPickerTestScreen,
  'alert-test': AlertTestScreen,
  'sheet-test': SheetTestScreen,
  'context-menu-test': ContextMenuTestScreen,
  'modal-navigation-test': ModalNavigationTestScreen,
  'long-scroll-test': LongScrollTestScreen,
  'sticky-footer-test': StickyFooterTestScreen,
  'parked-sheet-test': ParkedSheetTestScreen,
  'mask-sheet-test': MaskSheetTestScreen,
  'cover-content-test': CoverContentTestScreen,
  'gone-mask-test': GoneMaskTestScreen,
  'mask-rule-test': MaskRuleTestScreen,
  'gap-tabs-test': GapTabsTestScreen,
  'stack-test': StackTestScreen,
  'page-over-test': PageOverTestScreen,
  'own-cover-test': OwnCoverTestScreen,
  'overlay-test': OverlayTestScreen,
  'rows-test': RowsTestScreen,
  'environment-test': EnvironmentTestScreen,
  'permission-state': PermissionStateTestScreen,
  'live-ticker': LiveTickerTestScreen,
  'live-chart': LiveChartTestScreen,
  'late-draw': LateDrawTestScreen,
  'slide-in': SlideInTestScreen,
  'drawer-test': DrawerTestScreen,
  'tab-bar-test': TabBarTestScreen,
  'cover-test': CoverTestScreen,
  'story-intro-test': StoryIntroTestScreen,
  'web-chart-test': WebChartTestScreen,
  'check-widget-test': CheckWidgetTestScreen,
  'storage-test': StorageTestScreen,
  'user-switch-test': UserSwitchTestScreen,
};
