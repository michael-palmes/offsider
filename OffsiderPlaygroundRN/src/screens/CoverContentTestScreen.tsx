import { useEffect, useRef, useState } from 'react';
import { Pressable, ScrollView, StyleSheet, Text, TextInput, View } from 'react-native';

import { colours, fixtureLog, Readout, Screen, Target } from '../fixtures';

const splashMs = 4000;
const rows = Array.from({ length: 24 }, (_, index) => `Asset ${index + 1}`);

export function CoverContentTestScreen() {
  const [splash, setSplash] = useState(true);
  const [amount, setAmount] = useState('');
  const [picker, setPicker] = useState(false);
  const [pressed, setPressed] = useState('None');
  const timer = useRef<ReturnType<typeof setTimeout> | null>(null);

  const press = (what: string) => {
    fixtureLog('cover-content-test', `pressed ${what}`);
    setPressed(what);
  };
  const showSplash = () => {
    if (timer.current) clearTimeout(timer.current);
    setSplash(true);
    timer.current = setTimeout(() => setSplash(false), splashMs);
  };

  useEffect(() => {
    timer.current = setTimeout(() => setSplash(false), splashMs);
    return () => {
      if (timer.current) clearTimeout(timer.current);
    };
  }, []);

  const tooSmall = amount.length > 0 && Number(amount) < 10;

  return (
    <View style={styles.fill}>
      <Screen route="cover-content-test" style={styles.content}>
        <Readout id="cover-content-pressed" label={`Pressed: ${pressed}`} />
        <View testID="cover-content-card" collapsable={false} style={styles.card}>
          <Text style={styles.cardTitle}>Finish setting up</Text>
          <Text style={styles.cardText}>Add a photo and a short note so people know it is you before they reply.</Text>
        </View>
        <Pressable testID="cover-content-wrapper" accessibilityRole="button" onPress={() => press('Wrapper')} style={styles.wrapper}>
          <Text style={styles.currency}>NZ$</Text>
          <TextInput
            testID="cover-content-amount"
            value={amount}
            onChangeText={setAmount}
            placeholder="0.00"
            keyboardType="decimal-pad"
            style={styles.amount}
          />
        </Pressable>
        <View style={styles.errorBox}>
          {tooSmall && (
            <Text testID="cover-content-error" style={styles.error}>
              The smallest amount is 10
            </Text>
          )}
          <Pressable testID="cover-content-ghost" accessibilityRole="button" accessibilityLabel="Amount help" onPress={() => press('Ghost')} style={styles.ghost} />
        </View>
        <View style={styles.actions}>
          <Target id="cover-content-small" label="Type 5" onPress={() => setAmount('5')} style={styles.action} />
          <Target id="cover-content-picker" label="Open Picker" onPress={() => setPicker(true)} style={styles.action} />
          <Target id="cover-content-splash" label="Show Splash" onPress={showSplash} style={styles.action} />
        </View>
        <Readout id="cover-content-ready" label="First screen ready" />
      </Screen>
      {picker && (
        <View testID="cover-content-sheet" style={styles.sheet}>
          <View style={styles.sheetHeader}>
            <Text style={styles.sheetTitle}>Pick an asset</Text>
            <Target id="cover-content-close" label="Close" onPress={() => setPicker(false)} style={styles.close} />
          </View>
          <ScrollView testID="cover-content-list" style={styles.fill} contentOffset={{ x: 0, y: 30 }}>
            {rows.map((row) => (
              <Pressable key={row} testID={`cover-content-${row.toLowerCase().replace(' ', '-')}`} accessibilityRole="checkbox" accessibilityState={{ checked: false }} onPress={() => press(row)} style={styles.row}>
                <Text style={styles.rowText}>{row}</Text>
              </Pressable>
            ))}
          </ScrollView>
        </View>
      )}
      {splash && (
        <View testID="cover-content-splash-overlay" style={styles.splash}>
          <Text style={styles.splashText}>Getting things ready, one moment</Text>
        </View>
      )}
    </View>
  );
}

const styles = StyleSheet.create({
  fill: { flex: 1 },
  content: { padding: 16, gap: 12 },
  card: { borderRadius: 12, backgroundColor: colours.panel, overflow: 'hidden' },
  cardTitle: { fontSize: 17, fontWeight: '600', color: colours.text, padding: 12, paddingBottom: 0 },
  cardText: { fontSize: 15, color: colours.text, padding: 12 },
  wrapper: { flexDirection: 'row', alignItems: 'center', minHeight: 52, borderRadius: 8, backgroundColor: colours.panel },
  currency: { fontSize: 17, color: colours.text, paddingHorizontal: 12 },
  amount: { flex: 1, fontSize: 17, color: colours.text, minHeight: 52 },
  errorBox: { minHeight: 24 },
  error: { fontSize: 14, color: '#E5484D' },
  ghost: { position: 'absolute', left: 0, right: 0, top: 0, bottom: 0 },
  actions: { flexDirection: 'row', flexWrap: 'wrap', gap: 8 },
  action: { minWidth: 110, paddingHorizontal: 8 },
  sheet: { ...StyleSheet.absoluteFill, top: 80, backgroundColor: colours.background },
  sheetHeader: { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', padding: 12, backgroundColor: colours.panel, zIndex: 1 },
  sheetTitle: { fontSize: 17, color: colours.text },
  close: { width: 72 },
  row: { height: 48, justifyContent: 'center', paddingHorizontal: 16 },
  rowText: { fontSize: 15, color: colours.text },
  splash: { ...StyleSheet.absoluteFill, alignItems: 'center', justifyContent: 'center', backgroundColor: colours.background },
  splashText: { fontSize: 17, color: colours.text },
});
