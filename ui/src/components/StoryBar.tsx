import { useState } from 'react'
import { storySteps } from '../story'
import type { Strikewheel } from '../state/useStrikewheel'
import { resetDemo } from './Controls'

/** Guided walkthrough for the demo video: shows step n's caption, "Next" runs step n+1's transaction. */
export function StoryBar({ sw, onClose }: { sw: Strikewheel; onClose(): void }) {
  const [step, setStep] = useState(0)
  // A step can chain several sw.run calls; `busy` is briefly null between them, so guard with our own flag.
  const [inFlight, setInFlight] = useState(false)
  const locked = inFlight || !!sw.busy
  const cur = storySteps[step]
  const last = step === storySteps.length - 1

  const next = async () => {
    const target = storySteps[step + 1]
    if (!target || inFlight) return
    setInFlight(true)
    try {
      const ok = target.action ? await target.action(sw) : true
      if (ok) setStep(step + 1)
    } finally {
      setInFlight(false)
    }
  }
  const restart = async () => {
    setInFlight(true)
    try {
      if (await resetDemo(sw)) setStep(0)
    } finally {
      setInFlight(false)
    }
  }

  return (
    <div className="story" role="region" aria-label="Story mode">
      <div className="story-progress">
        {storySteps.map((_, k) => (
          <span key={k} className={k <= step ? 'on' : ''} />
        ))}
      </div>
      <div className="story-body">
        <div className="story-step">
          {step + 1} / {storySteps.length}
        </div>
        <div className="story-text">
          <h3>{cur.title}</h3>
          <p>{cur.caption}</p>
        </div>
        <div className="story-actions">
          <button className="ghost" disabled={locked} onClick={restart}>
            ↺ Restart
          </button>
          {!last && (
            <button className="primary" disabled={locked} onClick={next}>
              {locked ? <span className="spin" /> : null}
              Next: {storySteps[step + 1].title} ▸
            </button>
          )}
          <button className="ghost icon-btn" onClick={onClose} title="Hide story (S)">
            ✕
          </button>
        </div>
      </div>
    </div>
  )
}
