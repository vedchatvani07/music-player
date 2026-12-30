import React from 'react';

export interface MarqueeTextProps {
  text: string;
  /** True ONLY for the currently playing / active row. All other rows stay static. */
  active?: boolean;
  className?: string;
  title?: string;
}

/**
 * Active-row-only marquee. Inactive rows render static `text-overflow: ellipsis`
 * with zero off-screen CSS animation overhead.
 */
export const MarqueeText: React.FC<MarqueeTextProps> = ({ text, active = false, className = '', title }) => {
  if (!active) {
    return (
      <span className={`block truncate ${className}`} title={title ?? text}>
        {text}
      </span>
    );
  }
  return (
    <span className={`melo-marquee block overflow-hidden whitespace-nowrap ${className}`} title={title ?? text}>
      <span className="melo-marquee-track inline-block">{text}</span>
    </span>
  );
};
