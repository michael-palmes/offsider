import { useState } from 'react';
import { StyleSheet, TextInput, View } from 'react-native';

import { colours, fixtureLog, FullPage, Readout, Screen, Target, useHardwareBack } from '../fixtures';

const goneMaskAddress = 'fixture.reader@example.com';

export function GoneMaskTestScreen() {
  const [banner, setBanner] = useState(true);
  const [page, setPage] = useState(false);
  const [update, setUpdate] = useState(true);

  const open = () => {
    fixtureLog('gone-mask-test', 'open settings page');
    setUpdate(true);
    setPage(true);
  };
  const close = () => {
    fixtureLog('gone-mask-test', 'close settings page');
    setPage(false);
  };

  useHardwareBack(page, close);

  return (
    <View style={styles.root}>
      <Screen route="gone-mask-test" style={styles.content}>
        {banner && <Readout id="gone-mask-banner" label="Saved" style={styles.banner} />}
        <Readout id="gone-mask-account" label={`Signed in as ${goneMaskAddress}`} style={styles.row} />
        <Readout id="gone-mask-notice" label="Offer ends soon" style={styles.row} />
        <Readout id="gone-mask-phone" label="Call 0400 111 222 today" style={styles.row} />
        <TextInput
          testID="gone-mask-email"
          accessibilityLabel="Email"
          defaultValue={goneMaskAddress}
          autoCapitalize="none"
          autoCorrect={false}
          style={styles.field}
        />
        <View style={styles.actions}>
          <Target id="gone-mask-dismiss" label="Dismiss Banner" onPress={() => setBanner(false)} style={styles.action} />
          <Target id="gone-mask-restore" label="Show Banner" onPress={() => setBanner(true)} style={styles.action} />
          <Target id="gone-mask-open" label="Open Settings" onPress={open} style={styles.action} />
        </View>
      </Screen>
      {page && (
        <FullPage id="gone-mask-page" backId="gone-mask-back" titleId="gone-mask-page-title" title="Settings" onBack={close}>
          <View style={[styles.content, styles.fill]}>
            {update && <Readout id="gone-mask-update" label="Updated" style={styles.banner} />}
            <Target id="gone-mask-dismiss-update" label="Dismiss Update" onPress={() => setUpdate(false)} style={styles.action} />
            <Readout id="gone-mask-page-body" label="Choose what this device shares" style={[styles.row, styles.fill]} />
            <Readout id="gone-mask-page-footer" label="Settings apply at once" style={styles.row} />
          </View>
        </FullPage>
      )}
    </View>
  );
}

const styles = StyleSheet.create({
  root: { flex: 1, backgroundColor: colours.background },
  content: { padding: 16, gap: 12 },
  banner: { padding: 12, borderRadius: 8, backgroundColor: colours.accent },
  row: { padding: 12, backgroundColor: colours.panel },
  field: { minHeight: 44, paddingHorizontal: 12, borderRadius: 8, backgroundColor: colours.panel, color: colours.text },
  actions: { flexDirection: 'row', flexWrap: 'wrap', gap: 8 },
  fill: { flex: 1 },
  action: { minWidth: 120, paddingHorizontal: 8 },
});
