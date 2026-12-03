import { SwayvoLogo } from '@/components/app/swayvo';
import { SWAYVO } from '@/lib/swayvo-logo';

/** The brand side of the sign-in screens (the demo's person picker and the
 *  hosted sign-in): Count blue, white logo, peach downbeat. */
export function SignInBrand() {
  return (
      <section aria-labelledby="tagline" style={{ background: SWAYVO.blue, color: SWAYVO.white }}
        className="flex flex-col px-6 pb-8 pt-8 sm:px-10 lg:sticky lg:top-0 lg:h-dvh lg:px-14 lg:pb-14 lg:pt-12">
        <h1><SwayvoLogo tone="white" className="h-8 lg:h-10" /></h1>
        <div className="mt-10 lg:mt-auto">
          <p id="tagline" className="font-display text-[2.75rem] font-[850] leading-[0.92] tracking-[-0.02em] [font-stretch:112%] sm:text-[3.5rem] lg:text-[4.5rem]">
            Five, six, seven, <span style={{ color: SWAYVO.peach }}>eight.</span>
          </p>
          <Count />
          <p className="font-display text-[1.25rem] font-[800] leading-tight [font-stretch:112%] lg:text-[1.5rem]">More time for dance.</p>
          <p className="mt-2 max-w-md text-[0.9375rem] leading-relaxed text-white/85">
            Classes, registers, payments, messages and progress for dance schools.
          </p>
        </div>
      </section>
  );
}

/** The eight-count, drawn large: peach downbeat, beat five lifted. */
function Count() {
  const h = [100, 40, 40, 40, 72, 40, 40, 40];
  return (
    <div aria-hidden className="my-7 flex h-14 items-end gap-1.5 lg:my-9 lg:h-[72px]">
      {h.map((v, i) => (
        <span key={i} className="block w-3 rounded-[2px] lg:w-3.5"
          style={{ height: `${v}%`, marginLeft: i === 4 ? 8 : 0, background: i === 0 ? SWAYVO.peach : 'rgb(255 255 255 / 0.32)' }} />
      ))}
    </div>
  );
}
