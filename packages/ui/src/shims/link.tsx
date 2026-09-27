import React from 'react';
import { useNavigationStore } from '../store/useNavigationStore';

export default function Link({ href, children, onClick, ...props }: any) {
  const navigate = useNavigationStore((s) => s.navigate);

  const handleClick = (e: React.MouseEvent<HTMLAnchorElement>) => {
    const isInternal = href && !href.startsWith('http:') && !href.startsWith('https:') && !href.startsWith('//');
    if (isInternal) {
      e.preventDefault();
    }
    if (onClick) {
      try {
        onClick(e);
      } catch (err) {
        console.error('Link onClick error:', err);
      }
    }
    if (isInternal) {
      navigate(href);
    }
  };

  return (
    <a href={href} onClick={handleClick} {...props}>
      {children}
    </a>
  );
}
