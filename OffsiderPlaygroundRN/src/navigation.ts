import { createContext, useContext } from 'react';

type RouteInfo = { section: string; title: string; menuTitle: string; subtitle: string };

export const routeInfo = {
  'tap-test': {
    section: 'Touch & Gestures',
    title: 'Tap Test',
    menuTitle: 'Tap Test',
    subtitle: 'Displays coordinates of CLI taps',
  },
  'touch-control': {
    section: 'Touch & Gestures',
    title: 'Touch Control',
    menuTitle: 'Touch Control',
    subtitle: 'Touch down/up events',
  },
  'swipe-test': {
    section: 'Touch & Gestures',
    title: 'Swipe Test',
    menuTitle: 'Swipe Test',
    subtitle: 'Shows CLI swipe paths',
  },
  'multi-touch': {
    section: 'Touch & Gestures',
    title: 'Multi Touch',
    menuTitle: 'Multi Touch',
    subtitle: 'Two fingers held together',
  },
  'hold-drag': {
    section: 'Touch & Gestures',
    title: 'Hold Drag',
    menuTitle: 'Hold Drag',
    subtitle: 'A tile that drags only after a long press',
  },
  'gesture-presets': {
    section: 'Touch & Gestures',
    title: 'Gesture Presets',
    menuTitle: 'Gesture Presets',
    subtitle: 'Drag gesture classification',
  },
  'switch-test': {
    section: 'Touch & Gestures',
    title: 'Switch Test',
    menuTitle: 'Switch Test',
    subtitle: 'Native and custom switch controls',
  },
  'tab-view-test': {
    section: 'Touch & Gestures',
    title: 'TabView Test',
    menuTitle: 'TabView Test',
    subtitle: 'Tab switching',
  },
  'choice-test': {
    section: 'Touch & Gestures',
    title: 'Choice Test',
    menuTitle: 'Choice Test',
    subtitle: 'Checkboxes, radios, a switch and a combo box',
  },
  'text-input': {
    section: 'Input & Text',
    title: 'Text Input',
    menuTitle: 'Text Input',
    subtitle: 'Text typed by CLI commands',
  },
  'key-press': {
    section: 'Input & Text',
    title: 'Key Press',
    menuTitle: 'Key Press',
    subtitle: 'Detects CLI key events',
  },
  'key-sequence': {
    section: 'Input & Text',
    title: 'Key Sequence',
    menuTitle: 'Key Sequence',
    subtitle: 'Detects CLI key sequences',
  },
  'controlled-search-test': {
    section: 'Input & Text',
    title: 'Controlled Search',
    menuTitle: 'Controlled Search',
    subtitle: 'Search field that renders on every key',
  },
  'keypad-test': {
    section: 'Input & Text',
    title: 'Keypad Test',
    menuTitle: 'Keypad Test',
    subtitle: 'Price field fed by an in-app keypad',
  },
  'code-entry-test': {
    section: 'Input & Text',
    title: 'Code Entry',
    menuTitle: 'Code Entry',
    subtitle: 'Button over a hidden one-time-code input',
  },
  'sign-up': {
    section: 'Input & Text',
    title: 'Sign Up',
    menuTitle: 'Sign Up',
    subtitle: 'Email, then password and confirm',
  },
  'button-test': {
    section: 'Hardware',
    title: 'Button Test',
    menuTitle: 'Button Test',
    subtitle: 'Hardware button press detection',
  },
  'batch-test': {
    section: 'Batch',
    title: 'Batch Test',
    menuTitle: 'Batch Test',
    subtitle: 'State changes + delayed element appearance',
  },
  'batch-login-flow': {
    section: 'Batch',
    title: 'Batch Login',
    menuTitle: 'Batch Login Flow',
    subtitle: 'Multi-step login + loading + post-login action',
  },
  'slider-value-test': {
    section: 'Accessibility',
    title: 'Slider Value',
    menuTitle: 'Slider Value Test',
    subtitle: 'Numeric value with selector tap',
  },
  'searchable-test': {
    section: 'Accessibility',
    title: 'Searchable Test',
    menuTitle: 'Searchable Test',
    subtitle: 'Search field targeting',
  },
  'toolbar-picker-test': {
    section: 'Accessibility',
    title: 'Toolbar Picker',
    menuTitle: 'Toolbar Picker Test',
    subtitle: 'Header segmented picker targeting',
  },
  'alert-test': {
    section: 'Presentation',
    title: 'Alert Test',
    menuTitle: 'Alert Test',
    subtitle: 'Alert presentation and button targeting',
  },
  'sheet-test': {
    section: 'Presentation',
    title: 'Sheet Test',
    menuTitle: 'Sheet Test',
    subtitle: 'Sheet presentation and actions',
  },
  'context-menu-test': {
    section: 'Presentation',
    title: 'Context Menu',
    menuTitle: 'Context Menu Test',
    subtitle: 'Long press menu targeting',
  },
  'modal-navigation-test': {
    section: 'Presentation',
    title: 'Modal Navigation',
    menuTitle: 'Modal Navigation Test',
    subtitle: 'Modal route and nested navigation',
  },
  'long-scroll-test': {
    section: 'Presentation',
    title: 'Long Scroll',
    menuTitle: 'Long Scroll Test',
    subtitle: 'Dedicated long scroll coverage',
  },
  'sticky-footer-test': {
    section: 'Presentation',
    title: 'Sticky Footer',
    menuTitle: 'Sticky Footer Test',
    subtitle: 'Rows below the fold and a footer over them',
  },
  'parked-sheet-test': {
    section: 'Real-world RN',
    title: 'Parked Sheet',
    menuTitle: 'Parked Sheet Test',
    subtitle: 'Sheet kept mounted and parked off screen',
  },
  'gap-tabs-test': {
    section: 'Real-world RN',
    title: 'Gap Tabs',
    menuTitle: 'Gap Tabs Test',
    subtitle: 'Drawn tabs and a panel hidden from accessibility',
  },
  'mask-sheet-test': {
    section: 'Real-world RN',
    title: 'Mask Sheet',
    menuTitle: 'Mask Sheet Test',
    subtitle: 'A short sheet over values that stay drawn',
  },
  'cover-content-test': {
    section: 'Real-world RN',
    title: 'Cover Content',
    menuTitle: 'Cover Content Test',
    subtitle: 'Cards over their own text, a field in a wrapper, a ghost button, a splash',
  },
  'gone-mask-test': {
    section: 'Real-world RN',
    title: 'Gone Mask',
    menuTitle: 'Gone Mask Test',
    subtitle: 'Banners that go away beside masked text and under a page',
  },
  'mask-rule-test': {
    section: 'Real-world RN',
    title: 'Mask Rule',
    menuTitle: 'Mask Rule Test',
    subtitle: 'A password a toggle reveals and text nested in a masked row',
  },
  'stack-test': {
    section: 'Real-world RN',
    title: 'Mounted Stack',
    menuTitle: 'Mounted Stack Test',
    subtitle: 'Previous pages stay mounted with the same ids',
  },
  'page-over-test': {
    section: 'Real-world RN',
    title: 'Page Over',
    menuTitle: 'Page Over Test',
    subtitle: 'A full page over a screen, drawn several ways',
  },
  'own-cover-test': {
    section: 'Real-world RN',
    title: 'Own Cover',
    menuTitle: 'Own Cover Test',
    subtitle: 'A step screen with its own empty wrappers, and real covers',
  },
  'overlay-test': {
    section: 'Real-world RN',
    title: 'Overlays',
    menuTitle: 'Overlay Test',
    subtitle: 'Banners, silent scrims and hidden controls',
  },
  'rows-test': {
    section: 'Real-world RN',
    title: 'Rows',
    menuTitle: 'Rows Test',
    subtitle: 'Merged row labels, live values, long list',
  },
  'environment-test': {
    section: 'Real-world RN',
    title: 'Environment',
    menuTitle: 'Environment Test',
    subtitle: 'Appearance, size, canvas and logging',
  },
  'permission-state': {
    section: 'Real-world RN',
    title: 'Permission State',
    menuTitle: 'Permission State',
    subtitle: 'Camera and notification permissions',
  },
  'live-ticker': {
    section: 'Real-world RN',
    title: 'Live Ticker',
    menuTitle: 'Live Ticker Test',
    subtitle: 'Ticking values, a delayed push and two log toasts',
  },
  'live-chart': {
    section: 'Real-world RN',
    title: 'Live Chart',
    menuTitle: 'Live Chart Test',
    subtitle: 'A chart whose groups keep moving on a page at rest',
  },
  'late-draw': {
    section: 'Real-world RN',
    title: 'Late Draw',
    menuTitle: 'Late Draw Test',
    subtitle: 'A page the tree lists before its pixels arrive',
  },
  'slide-in': {
    section: 'Real-world RN',
    title: 'Slide In',
    menuTitle: 'Slide In Test',
    subtitle: 'A target that slides in after a delay',
  },
  'drawer-test': {
    section: 'Real-world RN',
    title: 'Side Drawer',
    menuTitle: 'Side Drawer Test',
    subtitle: 'A drawer kept mounted beneath the page while closed',
  },
  'tab-bar-test': {
    section: 'Real-world RN',
    title: 'Tab Bar',
    menuTitle: 'Tab Bar Test',
    subtitle: 'A list under a tab bar, a footer bar and a mounted tab',
  },
  'cover-test': {
    section: 'Real-world RN',
    title: 'Cover',
    menuTitle: 'Cover Test',
    subtitle: 'An app keypad over a field, stacked pages',
  },
  'story-intro-test': {
    section: 'Real-world RN',
    title: 'Story Intro',
    menuTitle: 'Story Intro Test',
    subtitle: 'Three timed pages in a row, one id on the container',
  },
  'web-chart-test': {
    section: 'Real-world RN',
    title: 'Web Chart',
    menuTitle: 'Web Chart Test',
    subtitle: 'A web view canvas fed ticks, with pinch and pan',
  },
  'check-widget-test': {
    section: 'Real-world RN',
    title: 'Check Widget',
    menuTitle: 'Check Widget Test',
    subtitle: 'A sign-in form with a human check in a web view',
  },
  'storage-test': {
    section: 'Real-world RN',
    title: 'Storage',
    menuTitle: 'Storage Test',
    subtitle: 'Two keys written to app storage',
  },
  'user-switch-test': {
    section: 'Real-world RN',
    title: 'User Switch',
    menuTitle: 'User Switch Test',
    subtitle: 'Sign in, sign out and switch test users',
  },
} satisfies Record<string, RouteInfo>;

export type RouteId = keyof typeof routeInfo;

export const routeIds = Object.keys(routeInfo) as RouteId[];

export function isRouteId(value: unknown): value is RouteId {
  return typeof value === 'string' && Object.prototype.hasOwnProperty.call(routeInfo, value);
}

export function markerId(route: RouteId): string {
  return route === 'batch-login-flow' ? 'batch-login-screen' : `${route}-screen`;
}

const screenUrl = /^offsiderplaygroundrn:\/\/screen\/([a-z-]+)\/?(\?intro=1)?$/;

export function routeFromUrl(url: string | null): RouteId | null {
  const match = url?.match(screenUrl);
  return match && isRouteId(match[1]) ? match[1] : null;
}

/** `?intro=1` on a screen link shows the story intro first, as a first launch would. */
export function introFromUrl(url: string | null): boolean {
  return url?.match(screenUrl)?.[2] !== undefined;
}

export type Navigation = { push: (route: RouteId) => void; pop: () => void };

export const NavigationContext = createContext<Navigation>({ push: () => {}, pop: () => {} });

export function useNavigation(): Navigation {
  return useContext(NavigationContext);
}
