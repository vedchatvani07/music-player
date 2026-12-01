import React, { useEffect, useRef, useMemo } from 'react';
import { LyricStyleProps } from '../types';
import { usePlayerStore } from '../../store/usePlayerStore';
import { isSpiderManTrack } from './spiderManEasterEgg';

interface WordNode {
  x: number;
  y: number;
  angle: number;
  radius: number;
  text: string;
}

interface LegDef {
  // Knee relative to joint
  kneeOffsetX: number;
  kneeOffsetY: number;
  // Tip relative to knee
  tipOffsetX: number;
  tipOffsetY: number;
}

export const WebStyle: React.FC<LyricStyleProps> = ({
  activeSnapshot,
  trackTitle,
  trackArtist,
  trackAlbum,
  className,
}) => {
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const { activeLine, activeWordIndex, wordProgress, isInstrumental } = activeSnapshot;

  const playerTrack = usePlayerStore((s) => s.currentTrack);
  const effectiveTitle = trackTitle ?? playerTrack?.title;
  const effectiveArtist = trackArtist ?? playerTrack?.artist;
  const effectiveAlbum = trackAlbum ?? (playerTrack as any)?.album;

  const isSpiderMan = useMemo(() => {
    return isSpiderManTrack(effectiveTitle, effectiveArtist, effectiveAlbum);
  }, [effectiveTitle, effectiveArtist, effectiveAlbum]);

  const prevLineIdRef = useRef<string | null>(null);
  const fadeAlphaRef = useRef<number>(1.0);
  const lastTimeRef = useRef<number>(performance.now());
  const lastWordIndexRef = useRef<number>(-1);
  const silkGlowPulseRef = useRef<number>(0);
  const spiderManBlendRef = useRef<number>(isSpiderMan ? 1 : 0);

  useEffect(() => {
    let animId: number;

    const render = (now: number) => {
      const dt = Math.min(0.08, (now - lastTimeRef.current) / 1000);
      lastTimeRef.current = now;

      const canvas = canvasRef.current;
      if (!canvas) return;
      const ctx = canvas.getContext('2d');
      if (!ctx) return;

      const rect = canvas.getBoundingClientRect();
      const dpr = window.devicePixelRatio || 1;
      const width = rect.width;
      const height = rect.height;

      if (canvas.width !== width * dpr || canvas.height !== height * dpr) {
        canvas.width = width * dpr;
        canvas.height = height * dpr;
      }

      ctx.save();
      ctx.scale(dpr, dpr);
      ctx.clearRect(0, 0, width, height);

      const centerX = width * 0.5;
      const centerY = height * 0.47;
      const minDimension = Math.min(width, height);

      // Handle line transitions
      const currentLineId = activeLine?.id || (activeLine?.text ?? null);
      if (currentLineId !== prevLineIdRef.current) {
        prevLineIdRef.current = currentLineId;
        fadeAlphaRef.current = 0.25;
      } else {
        fadeAlphaRef.current = Math.min(1.0, fadeAlphaRef.current + dt * 3.5);
      }

      // Check new word arrival -> trigger pulse
      if (activeWordIndex !== lastWordIndexRef.current) {
        lastWordIndexRef.current = activeWordIndex;
        silkGlowPulseRef.current = 1.0;
      }

      silkGlowPulseRef.current = Math.max(0, silkGlowPulseRef.current - dt * 2.6);

      // Smooth transition for Spider-Man Easter egg toggle
      const targetSpiderBlend = isSpiderMan ? 1.0 : 0.0;
      spiderManBlendRef.current += (targetSpiderBlend - spiderManBlendRef.current) * Math.min(1.0, dt * 5.0);
      const easterEggActive = spiderManBlendRef.current > 0.05;

      ctx.globalAlpha = fadeAlphaRef.current;

      const words = activeLine?.words || [];
      const count = words.length;

      // ── Radial Word Node Layout ──
      const nodes: WordNode[] = [];
      const innerRadius = Math.max(110, minDimension * 0.27);
      const outerRadius = Math.max(180, minDimension * 0.45);

      for (let i = 0; i < count; i++) {
        const angleSpread = count <= 4 ? Math.PI * 1.4 : Math.PI * 1.85;
        const startAngle = -Math.PI * 0.5 - angleSpread * 0.5;
        const angle = startAngle + (i / Math.max(1, count - 1)) * angleSpread;

        const tier = i % 2 === 0 ? 0 : 1;
        const radius = innerRadius + tier * (outerRadius - innerRadius);

        const jx = Math.sin(i * 3.1) * 12;
        const jy = Math.cos(i * 2.7) * 10;

        nodes.push({
          x: centerX + Math.cos(angle) * radius + jx,
          y: centerY + Math.sin(angle) * radius + jy,
          angle,
          radius,
          text: words[i].text,
        });
      }

      // ── 1. Progressive Silk Spun to Words ──
      if (!isInstrumental && count > 0) {
        // A. Radial Spokes from Spider Center to Nodes
        for (let i = 0; i <= Math.min(activeWordIndex, count - 1); i++) {
          const node = nodes[i];
          const isCurrentSpoke = i === activeWordIndex;
          const spokeProgress = isCurrentSpoke ? Math.max(0.1, Math.min(1, wordProgress)) : 1;

          // Glowing silk gradient when Spider-Man easter egg active
          if (isCurrentSpoke) {
            if (easterEggActive) {
              const grad = ctx.createLinearGradient(centerX, centerY, node.x, node.y);
              grad.addColorStop(0, '#E11D48'); // Crimson red
              grad.addColorStop(1, '#2563EB'); // Electric blue

              if (silkGlowPulseRef.current > 0.05) {
                ctx.strokeStyle = `rgba(225, 29, 72, ${0.45 * silkGlowPulseRef.current})`;
                ctx.lineWidth = 4.5;
                ctx.beginPath();
                ctx.moveTo(centerX, centerY);
                ctx.lineTo(node.x, node.y);
                ctx.stroke();
              }

              ctx.strokeStyle = grad;
              ctx.lineWidth = 2.2;
              ctx.shadowColor = 'rgba(225, 29, 72, 0.7)';
              ctx.shadowBlur = 10;
            } else {
              if (silkGlowPulseRef.current > 0.05) {
                ctx.strokeStyle = `rgba(255, 255, 255, ${0.4 * silkGlowPulseRef.current})`;
                ctx.lineWidth = 4.0;
                ctx.beginPath();
                ctx.moveTo(centerX, centerY);
                ctx.lineTo(node.x, node.y);
                ctx.stroke();
              }

              ctx.strokeStyle = 'rgba(255, 255, 255, 0.9)';
              ctx.lineWidth = 1.8;
              ctx.shadowBlur = 0;
            }
          } else {
            ctx.strokeStyle = 'rgba(255, 255, 255, 0.22)';
            ctx.lineWidth = 1.0;
            ctx.shadowBlur = 0;
          }

          ctx.beginPath();
          ctx.moveTo(centerX, centerY);
          ctx.lineTo(
            centerX + (node.x - centerX) * spokeProgress,
            centerY + (node.y - centerY) * spokeProgress
          );
          ctx.stroke();
          ctx.shadowBlur = 0;
        }

        // B. Catenary Silk Web Strands connecting consecutive nodes
        for (let i = 0; i < Math.min(activeWordIndex, count - 1); i++) {
          const p1 = nodes[i];
          const p2 = nodes[i + 1];

          const isCurrentSegment = i === activeWordIndex - 1;
          const arcProgress = isCurrentSegment ? Math.max(0.05, Math.min(1, wordProgress)) : 1;

          const midX = (p1.x + p2.x) * 0.5;
          const midY = (p1.y + p2.y) * 0.5;
          const sagFactor = 0.82;
          const cpX = centerX + (midX - centerX) * sagFactor;
          const cpY = centerY + (midY - centerY) * sagFactor;

          if (isCurrentSegment && easterEggActive) {
            const grad = ctx.createLinearGradient(p1.x, p1.y, p2.x, p2.y);
            grad.addColorStop(0, '#E11D48');
            grad.addColorStop(1, '#2563EB');
            ctx.strokeStyle = grad;
            ctx.lineWidth = 2.2;
            ctx.shadowColor = 'rgba(37, 99, 235, 0.6)';
            ctx.shadowBlur = 8;
          } else {
            ctx.strokeStyle = isCurrentSegment
              ? 'rgba(255, 255, 255, 0.92)'
              : 'rgba(255, 255, 255, 0.24)';
            ctx.lineWidth = isCurrentSegment ? 2.0 : 1.1;
            ctx.shadowBlur = 0;
          }

          ctx.beginPath();
          ctx.moveTo(p1.x, p1.y);

          if (arcProgress >= 0.99) {
            ctx.quadraticCurveTo(cpX, cpY, p2.x, p2.y);
          } else {
            const t = arcProgress;
            const qx = (1 - t) * (1 - t) * p1.x + 2 * (1 - t) * t * cpX + t * t * p2.x;
            const qy = (1 - t) * (1 - t) * p1.y + 2 * (1 - t) * t * cpY + t * t * p2.y;
            const currentCpX = (1 - t) * p1.x + t * cpX;
            const currentCpY = (1 - t) * p1.y + t * cpY;
            ctx.quadraticCurveTo(currentCpX, currentCpY, qx, qy);
          }
          ctx.stroke();
          ctx.shadowBlur = 0;
        }
      }

      // ── 2. Realistic Sleek Emblem Spider ──
      ctx.save();
      ctx.translate(centerX, centerY);

      // Spider scale based on viewport
      const spiderScale = Math.max(1.4, Math.min(2.0, minDimension / 380));
      ctx.scale(spiderScale, spiderScale);

      // Organic micro-animation: gentle predatory leg flex synced to music & clock
      const breath = Math.sin(now * 0.0028) * 0.08;
      const flexA = Math.sin(now * 0.0035) * 1.5;
      const flexB = Math.cos(now * 0.0031) * 1.5;

      // 8 Articulated Curved Legs definitions (4 pairs: front 2 sweep forward/up, rear 2 sweep back/down)
      // Segment 1 (joint -> knee), Segment 2 (knee -> razor tip)
      const leftLegs: Array<{ jointX: number; jointY: number; kneeX: number; kneeY: number; tipX: number; tipY: number }> = [
        // Leg 1 (Front): sweeps up and forward
        {
          jointX: -4.5,
          jointY: -11,
          kneeX: -16 + flexA,
          kneeY: -22 + flexB,
          tipX: -10 + flexA * 0.5,
          tipY: -36 + flexB,
        },
        // Leg 2 (Upper-mid): sweeps wide up and outward
        {
          jointX: -6.0,
          jointY: -7,
          kneeX: -26 + flexB,
          kneeY: -14 + flexA,
          tipX: -22 + flexB * 0.5,
          tipY: -26 + flexA,
        },
        // Leg 3 (Lower-mid): sweeps outward and downward
        {
          jointX: -6.0,
          jointY: -2,
          kneeX: -25 - flexA,
          kneeY: 8 + flexB,
          tipX: -18 - flexA * 0.5,
          tipY: 24 + flexB,
        },
        // Leg 4 (Rear): sweeps sharp down and backward
        {
          jointX: -4.5,
          jointY: 2,
          kneeX: -15 - flexB,
          kneeY: 17 + flexA,
          tipX: -9 - flexB * 0.5,
          tipY: 34 + flexA,
        },
      ];

      // Mirror for right legs
      const rightLegs = leftLegs.map((l) => ({
        jointX: -l.jointX,
        jointY: l.jointY,
        kneeX: -l.kneeX,
        kneeY: l.kneeY,
        tipX: -l.tipX,
        tipY: l.tipY,
      }));

      // Helper function to draw tapered 2-segment articulated leg
      const drawArticulatedLeg = (
        jointX: number,
        jointY: number,
        kneeX: number,
        kneeY: number,
        tipX: number,
        tipY: number,
        strokeColor: string,
        glowColor?: string
      ) => {
        ctx.save();
        if (glowColor) {
          ctx.shadowColor = glowColor;
          ctx.shadowBlur = 10;
        }

        // Segment 1: Thicker coxa/femur
        ctx.strokeStyle = strokeColor;
        ctx.lineWidth = 2.4;
        ctx.lineCap = 'round';
        ctx.beginPath();
        ctx.moveTo(jointX, jointY);
        ctx.quadraticCurveTo(
          (jointX + kneeX) * 0.5 - 1.5,
          (jointY + kneeY) * 0.5,
          kneeX,
          kneeY
        );
        ctx.stroke();

        // Knee joint accent dot
        ctx.fillStyle = strokeColor;
        ctx.beginPath();
        ctx.arc(kneeX, kneeY, 1.4, 0, Math.PI * 2);
        ctx.fill();

        // Segment 2: Razor-tapered tibia/tarsus down to needle tip
        ctx.lineWidth = 1.4;
        ctx.beginPath();
        ctx.moveTo(kneeX, kneeY);
        ctx.quadraticCurveTo(
          (kneeX + tipX) * 0.5,
          (kneeY + tipY) * 0.5 + 1.0,
          tipX,
          tipY
        );
        ctx.stroke();

        // Needle tip highlight
        ctx.beginPath();
        ctx.arc(tipX, tipY, 0.75, 0, Math.PI * 2);
        ctx.fill();

        ctx.restore();
      };

      // Helper function to draw half of the sculpted spider body
      const drawBodyHalf = (isLeft: boolean, fillColor: string, strokeColor: string, glowColor?: string) => {
        ctx.save();
        if (glowColor) {
          ctx.shadowColor = glowColor;
          ctx.shadowBlur = 12;
        }

        const sign = isLeft ? -1 : 1;

        // 1. Angular sculpted cephalothorax (head/thorax)
        ctx.fillStyle = fillColor;
        ctx.strokeStyle = strokeColor;
        ctx.lineWidth = 1.0;

        ctx.beginPath();
        ctx.moveTo(0, -18); // Top crest
        ctx.lineTo(sign * 2.5, -23); // Sharp pedipalp / fang
        ctx.lineTo(sign * 4.0, -17);
        ctx.lineTo(sign * 7.5, -10); // Shoulder
        ctx.lineTo(sign * 6.5, -3);  // Mid-thorax
        ctx.lineTo(sign * 3.0, 0);   // Waist (pedicel)
        ctx.lineTo(0, 0);            // Centerline
        ctx.closePath();
        ctx.fill();
        ctx.stroke();

        // 2. Pointed teardrop abdomen
        ctx.beginPath();
        ctx.moveTo(0, 1);
        ctx.lineTo(sign * 4.0, 2);
        ctx.bezierCurveTo(
          sign * 9.5, 6 + breath * 4,
          sign * 8.5, 18,
          0, 26 // Razor-sharp spinneret tip
        );
        ctx.closePath();
        ctx.fill();
        ctx.stroke();

        // 3. Specular inner emblem highlight ridge
        ctx.strokeStyle = strokeColor;
        ctx.lineWidth = 0.8;
        ctx.beginPath();
        ctx.moveTo(sign * 2.0, -12);
        ctx.lineTo(sign * 4.0, -8);
        ctx.stroke();

        ctx.beginPath();
        ctx.moveTo(sign * 2.5, 5);
        ctx.lineTo(sign * 4.5, 12);
        ctx.lineTo(sign * 1.5, 20);
        ctx.stroke();

        ctx.restore();
      };

      if (easterEggActive) {
        // ── SPIDER-MAN 50/50 CENTERLINE SPLIT ──
        // Left Half: Crimson Red (#E11D48) with red outer glow
        ctx.save();
        ctx.beginPath();
        ctx.rect(-100, -100, 100, 200);
        ctx.clip();

        // Left legs
        leftLegs.forEach((l) => {
          drawArticulatedLeg(
            l.jointX,
            l.jointY,
            l.kneeX,
            l.kneeY,
            l.tipX,
            l.tipY,
            '#E11D48',
            'rgba(225, 29, 72, 0.55)'
          );
        });

        // Left body
        drawBodyHalf(
          true,
          '#E11D48',
          '#FDA4AF',
          'rgba(225, 29, 72, 0.65)'
        );
        ctx.restore();

        // Right Half: Electric Blue (#2563EB) with blue outer glow
        ctx.save();
        ctx.beginPath();
        ctx.rect(0, -100, 100, 200);
        ctx.clip();

        // Right legs
        rightLegs.forEach((l) => {
          drawArticulatedLeg(
            l.jointX,
            l.jointY,
            l.kneeX,
            l.kneeY,
            l.tipX,
            l.tipY,
            '#2563EB',
            'rgba(37, 99, 235, 0.55)'
          );
        });

        // Right body
        drawBodyHalf(
          false,
          '#2563EB',
          '#93C5FD',
          'rgba(37, 99, 235, 0.65)'
        );
        ctx.restore();

        // Centerline fine seam
        ctx.strokeStyle = 'rgba(255, 255, 255, 0.4)';
        ctx.lineWidth = 0.8;
        ctx.beginPath();
        ctx.moveTo(0, -18);
        ctx.lineTo(0, 26);
        ctx.stroke();
      } else {
        // ── DEFAULT OBSIDIAN-GUNMETAL REALISTIC SPIDER ──
        // Legs (Sleek silver-white with fine specular highlights)
        leftLegs.forEach((l) => {
          drawArticulatedLeg(
            l.jointX,
            l.jointY,
            l.kneeX,
            l.kneeY,
            l.tipX,
            l.tipY,
            'rgba(255, 255, 255, 0.92)',
            'rgba(255, 255, 255, 0.25)'
          );
        });

        rightLegs.forEach((l) => {
          drawArticulatedLeg(
            l.jointX,
            l.jointY,
            l.kneeX,
            l.kneeY,
            l.tipX,
            l.tipY,
            'rgba(255, 255, 255, 0.92)',
            'rgba(255, 255, 255, 0.25)'
          );
        });

        // Body: Left & Right halves with metallic dark gradient & silver rim
        drawBodyHalf(
          true,
          '#1C202A',
          'rgba(255, 255, 255, 0.85)',
          'rgba(255, 255, 255, 0.2)'
        );
        drawBodyHalf(
          false,
          '#1C202A',
          'rgba(255, 255, 255, 0.85)',
          'rgba(255, 255, 255, 0.2)'
        );

        // Centerline metallic highlight
        ctx.strokeStyle = 'rgba(255, 255, 255, 0.6)';
        ctx.lineWidth = 0.9;
        ctx.beginPath();
        ctx.moveTo(0, -16);
        ctx.lineTo(0, 24);
        ctx.stroke();
      }

      ctx.restore();

      // ── 3. Word Nodes & Dynamic Growth ──
      nodes.forEach((node, idx) => {
        const isCurrent = idx === activeWordIndex;
        const isPast = idx < activeWordIndex;
        const isFuture = idx > activeWordIndex;

        if (isFuture && idx > activeWordIndex + 1) return;

        // Node anchor sparkle
        if (isCurrent) {
          const glowGrad = ctx.createRadialGradient(node.x, node.y, 0, node.x, node.y, 26);
          if (easterEggActive) {
            glowGrad.addColorStop(0, 'rgba(255, 255, 255, 0.98)');
            glowGrad.addColorStop(0.35, 'rgba(225, 29, 72, 0.6)');
            glowGrad.addColorStop(0.7, 'rgba(37, 99, 235, 0.35)');
            glowGrad.addColorStop(1, 'rgba(37, 99, 235, 0)');
          } else {
            glowGrad.addColorStop(0, 'rgba(255, 255, 255, 0.98)');
            glowGrad.addColorStop(0.35, 'rgba(254, 215, 170, 0.55)');
            glowGrad.addColorStop(1, 'rgba(254, 215, 170, 0)');
          }

          ctx.fillStyle = glowGrad;
          ctx.beginPath();
          ctx.arc(node.x, node.y, 26, 0, Math.PI * 2);
          ctx.fill();

          ctx.fillStyle = '#FFFFFF';
          ctx.beginPath();
          ctx.arc(node.x, node.y, 4.5, 0, Math.PI * 2);
          ctx.fill();
        } else if (isPast) {
          ctx.fillStyle = 'rgba(255, 255, 255, 0.5)';
          ctx.beginPath();
          ctx.arc(node.x, node.y, 2.5, 0, Math.PI * 2);
          ctx.fill();
        } else if (isFuture) {
          ctx.fillStyle = 'rgba(255, 255, 255, 0.2)';
          ctx.beginPath();
          ctx.arc(node.x, node.y, 1.5, 0, Math.PI * 2);
          ctx.fill();
        }

        // Word Text with Active Growth
        ctx.save();
        ctx.textAlign = 'center';
        ctx.textBaseline = 'middle';

        const labelDist = isCurrent ? 24 : 18;
        const rawLx = node.x + Math.cos(node.angle) * labelDist;
        const ly = node.y + Math.sin(node.angle) * labelDist;

        const clampLabelX = (fontStr: string, safeInset: number) => {
          ctx.font = fontStr;
          const halfW = ctx.measureText(node.text).width * 0.5;
          const minSafeX = halfW + safeInset;
          const maxSafeX = Math.max(minSafeX, width - halfW - safeInset);
          return Math.max(minSafeX, Math.min(maxSafeX, rawLx));
        };

        if (isCurrent) {
          const popScale = 1.0 + Math.sin(Math.min(1, wordProgress) * Math.PI) * 0.35;
          const fontSize = Math.round(22 * popScale);
          const lx = clampLabelX(`bold ${fontSize}px system-ui, -apple-system, sans-serif`, 22);

          if (easterEggActive) {
            // Dual-tone Crimson & Cobalt glow
            ctx.shadowColor = 'rgba(225, 29, 72, 0.85)';
            ctx.shadowBlur = 18;

            const textGrad = ctx.createLinearGradient(lx - 25, ly - 10, lx + 25, ly + 10);
            textGrad.addColorStop(0, '#FF4D6D');
            textGrad.addColorStop(1, '#60A5FA');
            ctx.fillStyle = textGrad;
            ctx.fillText(node.text, lx, ly);

            ctx.shadowColor = 'rgba(37, 99, 235, 0.85)';
            ctx.shadowBlur = 10;
            ctx.fillText(node.text, lx, ly);
          } else {
            ctx.shadowColor = 'rgba(255, 255, 255, 0.85)';
            ctx.shadowBlur = 16;
            ctx.fillStyle = '#FFFFFF';
            ctx.fillText(node.text, lx, ly);

            ctx.shadowBlur = 0;
            ctx.fillText(node.text, lx, ly);
          }
        } else if (isPast) {
          const fontSize = Math.round(16 * 0.78);
          const lx = clampLabelX(`500 ${fontSize}px system-ui, -apple-system, sans-serif`, 14);
          ctx.fillStyle = 'rgba(255, 255, 255, 0.45)';
          ctx.fillText(node.text, lx, ly);
        } else if (isFuture) {
          const fontSize = 12;
          const lx = clampLabelX(`400 ${fontSize}px system-ui, -apple-system, sans-serif`, 14);
          ctx.fillStyle = 'rgba(255, 255, 255, 0.2)';
          ctx.fillText(node.text, lx, ly);
        }

        ctx.restore();
      });

      ctx.restore();
      animId = requestAnimationFrame(render);
    };

    animId = requestAnimationFrame(render);
    return () => cancelAnimationFrame(animId);
  }, [activeSnapshot, isSpiderMan]);

  return (
    <div className={`relative w-full h-full flex items-center justify-center overflow-hidden ${className || ''}`}>
      <canvas
        ref={canvasRef}
        className="w-full h-full block select-none pointer-events-none"
      />
    </div>
  );
};
