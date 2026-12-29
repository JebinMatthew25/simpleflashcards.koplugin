"""Make test cases for flashcards_fsrs.lua from py-fsrs (pip install fsrs==6.3.5).

    python3 tests/fsrs_parity.py > /tmp/cases.json
    luajit tests/fsrs_parity.lua /tmp/cases.json

Random review histories (ratings at random delays, from a minute to a year) are played
through py-fsrs, with fuzzing on and its random numbers recorded, so the Lua port can be
fed the same numbers and must reach the same cards.
"""
import json, random, sys
from datetime import datetime, timedelta, timezone

import fsrs
import fsrs.scheduler as fs

rng = random.Random(int(sys.argv[1]) if len(sys.argv) > 1 else 7)
EPOCH = datetime(1970, 1, 1, tzinfo=timezone.utc)
ts = lambda d: (d - EPOCH).total_seconds() if d else None
DELAYS = [30, 60, 300, 600, 3600, 6 * 3600, 86400, 2 * 86400, 5 * 86400, 12 * 86400,
          30 * 86400, 90 * 86400, 365 * 86400]

cases = []
for n in range(int(sys.argv[2]) if len(sys.argv) > 2 else 3000):
    fuzz = n % 2 == 0
    steps = rng.choice([((60, 600), (600,)), ((60,), ()), ((), (600,)), ((60, 600, 3600), (600, 1800))])
    retention = rng.choice([0.9, 0.85, 0.95])
    s = fsrs.Scheduler(desired_retention=retention, enable_fuzzing=fuzz,
                       learning_steps=[timedelta(seconds=x) for x in steps[0]],
                       relearning_steps=[timedelta(seconds=x) for x in steps[1]])
    randoms = []
    def rec():
        x = rng.random(); randoms.append(x); return x
    fs.random = rec
    now = datetime(2026, 1, 1, tzinfo=timezone.utc) + timedelta(seconds=rng.randrange(86400))
    card = fsrs.Card(due=now)
    history = []
    for _ in range(rng.randint(1, 25)):
        now = now + timedelta(seconds=rng.choice(DELAYS) + rng.randrange(600))
        rating = rng.randint(1, 4)
        card, _ = s.review_card(card, fsrs.Rating(rating), now)
        history.append({'rating': rating, 'now': ts(now), 'state': int(card.state), 'step': card.step,
                        'stability': card.stability, 'difficulty': card.difficulty,
                        'due': ts(card.due), 'r': s.get_card_retrievability(card, now + timedelta(days=3))})
    cases.append({'fuzz': fuzz, 'retention': retention, 'steps': steps, 'start': history[0]['now'],
                  'randoms': randoms, 'history': history})
json.dump(cases, sys.stdout)
