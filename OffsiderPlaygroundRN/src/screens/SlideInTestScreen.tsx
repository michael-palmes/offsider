import { useRef, useState } from 'react';
import { Animated, Easing, LayoutChangeEvent, StyleSheet, View } from 'react-native';

import { Readout, Screen, Target } from '../fixtures';

const delayMs = 800;
const slideMs = 1600;
const size = 44;

/// A small target that comes up well after the tap that asks for it, then slides across a lane, so a selector finds it while it still moves.
export function SlideInTestScreen() {
  const [shown, setShown] = useState(false);
  const [taps, setTaps] = useState(0);
  const [laneWidth, setLaneWidth] = useState(0);
  const x = useRef(new Animated.Value(0)).current;

  const slideIn = () => {
    setTaps(0);
    setShown(false);
    x.setValue(-size / 2);
    setTimeout(() => {
      setShown(true);
      Animated.timing(x, { toValue: laneWidth - size, duration: slideMs, easing: Easing.linear, useNativeDriver: true }).start();
    }, delayMs);
  };

  const measure = (event: LayoutChangeEvent) => setLaneWidth(event.nativeEvent.layout.width);

  return (
    <Screen route="slide-in" style={styles.content}>
      <Target id="slide-in-start" label="Slide In Later" onPress={slideIn} />
      <Readout id="slide-in-taps" label={`Slide taps: ${taps}`} />
      <View style={styles.lane} onLayout={measure}>
        {shown ? (
          <Animated.View style={[styles.mover, { transform: [{ translateX: x }] }]}>
            <Target id="slide-in-target" label="Go" onPress={() => setTaps((count) => count + 1)} style={styles.target} />
          </Animated.View>
        ) : null}
      </View>
    </Screen>
  );
}

const styles = StyleSheet.create({
  content: {
    alignItems: 'center',
    gap: 16,
    padding: 16,
  },
  lane: {
    alignSelf: 'stretch',
    height: size,
  },
  mover: {
    height: size,
    left: 0,
    position: 'absolute',
    top: 0,
    width: size,
  },
  target: {
    height: size,
    minHeight: size,
    minWidth: size,
    paddingHorizontal: 0,
    paddingVertical: 0,
    width: size,
  },
});
