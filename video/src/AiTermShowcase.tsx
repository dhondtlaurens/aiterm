import React from 'react';
import { AbsoluteFill, Audio, Sequence, staticFile } from 'remotion';
import { ActStartContext } from './motion';
import { ACTS } from './timeline';
import { Act0ChaosToCalm } from './scenes/Act0ChaosToCalm';
import { Act1Workspace } from './scenes/Act1Workspace';
import { Act2TasksMultiAgent } from './scenes/Act2TasksMultiAgent';
import { Act3AttentionFocus } from './scenes/Act3AttentionFocus';
import { Act4ReviewsArchive } from './scenes/Act4ReviewsArchive';
import { Act5SignalsOperator } from './scenes/Act5SignalsOperator';
import { Act6RealWorkdays } from './scenes/Act6RealWorkdays';
import { Act7Outro } from './scenes/Act7Outro';

const SCENE_COMPONENTS: React.FC[] = [
  Act0ChaosToCalm,
  Act1Workspace,
  Act2TasksMultiAgent,
  Act3AttentionFocus,
  Act4ReviewsArchive,
  Act5SignalsOperator,
  Act6RealWorkdays,
  Act7Outro,
];

export const AiTermShowcase: React.FC = () => {
  return (
    <AbsoluteFill style={{ backgroundColor: '#0A0B0E' }}>
      <Audio src={staticFile('audio/master.wav')} />
      {ACTS.map((act, idx) => {
        const Scene = SCENE_COMPONENTS[idx];
        return (
          <Sequence key={act.slug} from={act.startFrame} durationInFrames={act.durationFrames} name={act.title}>
            <ActStartContext.Provider value={act.startFrame}>
              <Scene />
            </ActStartContext.Provider>
          </Sequence>
        );
      })}
    </AbsoluteFill>
  );
};
