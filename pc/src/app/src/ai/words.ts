import { isAboutMoney, shortName, type Problem, type ProviderId } from './models';

/** What went wrong and what to do about it, in a sentence. */
export function problemText(problem: Problem): string {
  switch (problem.kind) {
    case 'no-key':
      return `No API key for ${shortName(problem.provider)}.`;
    case 'invalid-key':
      return `${shortName(problem.provider)} refused the key: ${problem.detail}`;
    case 'limit':
      return `Too many requests, or the account’s credit or free quota is used up: ${problem.detail}`;
    case 'busy':
      return `The service is busy. Try again in a moment. ${problem.detail}`;
    case 'http':
      return `Error ${problem.status}: ${problem.detail}`;
    case 'slow':
      return `No answer for ${problem.seconds} seconds: the model is overloaded or thinking for too long.`;
    case 'refused':
      return 'The AI declined this request. Try wording it differently.';
    case 'truncated':
      return 'The answer was cut short. Try fewer songs.';
    case 'unreadable':
      return 'The AI’s answer couldn’t be read. Try again.';
    case 'nothing-found':
      return 'None of the suggested songs were found on YouTube Music.';
    case 'offline':
      return 'The service can’t be reached. Check your internet connection.';
  }
}

/** The same in two words, for a try that another one has already taken over from. */
export function problemReason(problem: Problem): string {
  switch (problem.kind) {
    case 'no-key':
      return 'no key saved';
    case 'invalid-key':
      return 'key refused';
    case 'limit':
      return isAboutMoney(problem.detail) ? 'no credit left' : 'limit reached';
    case 'http':
      if (problem.status === 402 || isAboutMoney(problem.detail)) return 'no credit left';
      return problem.status === 404 ? 'model not available' : 'service busy';
    case 'busy':
      return 'service busy';
    case 'refused':
      return 'request declined';
    case 'truncated':
    case 'unreadable':
      return 'unreadable answer';
    case 'nothing-found':
      return 'no songs found';
    case 'slow':
      return 'too slow';
    case 'offline':
      return 'not reachable';
  }
}

export const PRICING: Record<ProviderId, string> = {
  gemini:
    'Free tier: a Google AI Studio key works without a card, within daily limits for each model. With billing turned on you pay per use. A Gemini or Google One subscription doesn’t cover the API.',
  groq: 'Free tier: a GroqCloud key works without a card, within daily limits for each model (about a thousand requests a day on the larger models).',
  openrouter:
    'Free models only: BitChord uses just OpenRouter’s models marked free, which need no credit (about 50 requests a day without a top-up).',
};

export const durationText = (minutes: number): string =>
  minutes < 60 ? `${minutes} min` : `${Math.floor(minutes / 60)} h ${minutes % 60} min`;
