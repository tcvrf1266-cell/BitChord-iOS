// @vitest-environment happy-dom
import { beforeEach, describe, expect, it } from 'vitest';
import { useQuality } from '@/playback/quality';
import { usePlayer } from '@/state/player';
import { applyAnswers, QUESTIONS } from './ListeningQuiz';

beforeEach(() => {
  usePlayer.setState({ automix: false, crossfadeSec: 3, preferMusicOnly: false });
  useQuality.getState().setStep('LOW');
});

describe('the listening quiz', () => {
  it('sets how songs follow one another, one way at a time', () => {
    applyAnswers({ transitions: 'automix', videos: 'audio' });
    expect(usePlayer.getState()).toMatchObject({ automix: true, crossfadeSec: 0, preferMusicOnly: true });
    applyAnswers({ transitions: 'crossfade', videos: 'video' });
    expect(usePlayer.getState()).toMatchObject({ automix: false, crossfadeSec: 6, preferMusicOnly: false });
    applyAnswers({ transitions: 'gapless' });
    expect(usePlayer.getState()).toMatchObject({ automix: false, crossfadeSec: 0 });
  });

  it('gives everyone the best sound, and leaves alone what was not answered', () => {
    applyAnswers({ output: 'headphones' });
    expect(useQuality.getState().step).toBe('LOSSLESS');
    expect(usePlayer.getState().crossfadeSec).toBe(3);
    expect(QUESTIONS).toHaveLength(3);
  });
});
