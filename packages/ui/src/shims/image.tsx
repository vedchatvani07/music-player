import React from 'react';

// Mock Next.js Image for Vite
export default function Image({ src, alt, width, height, className, fill, style, ...props }: any) {
  let resolvedSrc = typeof src === 'string' ? src : '';
  if (resolvedSrc.startsWith('//')) {
    resolvedSrc = `https:${resolvedSrc}`;
  }

  return (
    <img 
      src={resolvedSrc} 
      alt={alt || ''} 
      width={width} 
      height={height} 
      className={className}
      referrerPolicy="no-referrer"
      style={{
        ...(fill ? { width: '100%', height: '100%', objectFit: 'cover' } : {}),
        ...style
      }}
      loading={props.priority ? "eager" : (props.loading || "eager")}
      decoding="async"
      {...props} 
    />
  );
}
