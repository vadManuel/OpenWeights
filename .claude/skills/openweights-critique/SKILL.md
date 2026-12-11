---
name: openweights-critique
description: Fresh-eyes UX and visual critique of an OpenWeights screen, design board or prototype (HTML mockups on the design canvas, simulator screenshots, or SwiftUI views) against the project's own rules: gym context, Liquid Glass on controls only, contrast, honest copy, and a look of its own. Use before building any screen change, and when asked to review or critique a design.
---

# OpenWeights critique

OpenWeights is a strength-first workout tracker: guided sets, rest timers, cardio, and an
AI assistant (any MCP chat) that plans workouts from a summary the phone shares. The
user's history stays on the phone. People use it in a gym: sweaty hands, phone on a bench
or a treadmill, glanced at from about a meter away, under bright lights, often between
hard sets. Light and dark mode both follow the system setting.

Review like a senior iOS designer seeing it for the first time. Report real problems
only, most important first, each as the problem and the exact change (numbers, hex,
copy). Keep it under the length asked for (default 400 words). Don't edit files.

## What to check

1. **The gym test.** Can the next action and the key number be read from a meter away?
   Primary action at least 56 pt tall, every target at least 44 pt, big tabular numbers
   for loads, reps and clocks. Nothing important hidden behind a gesture.
2. **Owner rulings (never overturn; flag a conflict instead).**
   - Liquid Glass only on the control layer: tab bar, toolbars, floating buttons, sheets,
     menus, toasts. Content (cards, rows, rings, big numbers) stays on solid ground.
   - The primary action is a solid fill, never glass.
   - Skip is never a one-tap button: it stays behind a menu.
   - No calorie estimate without sex, birth year, height and weight; body data is optional.
   - Warm-up and cool-down come only from the assistant's plan.
   - No serif typefaces anywhere: SF Pro (any width) or SF Pro Rounded only. In HTML
     mockups, check the render didn't fall back to a serif.
3. **Contrast.** Text 4.5:1 (3:1 at 24 pt and up), control edges and chart marks 3:1, in
   light AND dark mode. Compute the ratios; don't eyeball them. Colours that must be told
   apart also differ in lightness (they survive tinted widgets and colour blindness).
4. **A look of its own.** Name the nearest lookalike app and how close it is. Flag the
   generated-design tells: near-black with one neon accent; cream + serif + terracotta;
   tracked ALL-CAPS eyebrows above every heading; strings of "A · B · C"; identical
   rounded cards with one radius everywhere; gradient washes; arrows appended to buttons.
   The look should come from the subject: plates, bars, chalk, iron, rubber flooring,
   training logs, the gym's own signage.
5. **Copy.** Plain verbs, sentence case, says what happens ("Set done", "Log weight"),
   one name per action across the flow, errors say what to do, no filler.
6. **States.** Empty, loading, missing data, in progress, done, paused, long names,
   large loads (e.g. "1,002.5 × 10"), Dynamic Type at the largest sizes, VoiceOver labels.
7. **Data honesty.** The numbers on a mockup must add up (plate math, set counts,
   times, totals).

## Output

Prioritized list, then (when comparing options) a ranked recommendation in one
paragraph. If a fix changes a ruling above, say so and stop at the flag.
