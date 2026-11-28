import React, { useEffect, useRef } from 'react';
import { LyricStyleProps } from '../types';

interface WordNode {
  x: number;
  y: number;
  angle: number;
  radius: number;
  text: string;
}

interface LegPoseDef {
  bendMod: number[];
  reachMod: number[];
  angleOffset: number[];
}

// 4 distinct beat-synced poses for the 8 legs
const SPIDER_POSES: LegPoseDef[] = [
  // 0: Balanced Stalking (natural predatory poise)
  {
    bendMod: [0, 0, 0, 0, 0, 0, 0, 0],
    reachMod: [1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0],
    angleOffset: [0, 0, 0, 0, 0, 0, 0, 0],
  },
  // 1: Crouched Tense (tucked in, sharp high knees ready to spring)
  {
    bendMod: [-0.35, -0.4, 0.4, 0.45, 0.35, 0.4, -0.4, -0.45],
    reachMod: [0.82, 0.85, 0.84, 0.80, 0.82, 0.85, 0.84, 0.80],
    angleOffset: [0.1, 0.08, -0.08, -0.1, -0.1, -0.08, 0.08, 0.1],
  },
  // 2: Reaching Hunting (front legs reaching forward, rear legs anchored back)
  {
    bendMod: [0.25, 0.2, -0.15, -0.3, -0.25, -0.2, 0.15, 0.3],
    reachMod: [1.32, 1.25, 0.95, 0.9, 1.32, 1.25, 0.95, 0.9],
    angleOffset: [-0.18, -0.12, 0.1, 0.15, 0.18, 0.12, -0.1, -0.15],
  },
  // 3: Radial Splay (fully extended along web spokes)
  {
    bendMod: [0.1, 0.15, -0.1, -0.15, -0.1, -0.15, 0.1, 0.15],
    reachMod: [1.18, 1.22, 1.2, 1.15, 1.18, 1.22, 1.2, 1.15],
    angleOffset: [-0.08, 0, 0.05, 0.1, 0.08, 0, -0.05, -0.1],
  },
];

export const WebStyle: React.FC<LyricStyleProps> = ({
  activeSnapshot,
  className,
}) => {
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const { activeLine, activeWordIndex, wordProgress, isInstrumental } = activeSnapshot;

  const prevLineIdRef = useRef<string | null>(null);
  const fadeAlphaRef = useRef<number>(1.0);
  const lastTimeRef = useRef<number>(performance.now());
  const currentPoseIdxRef = useRef<number>(0);
  const targetPoseIdxRef = useRef<number>(0);
  const poseTransitionRef = useRef<number>(1.0); // 0..1 lerp
  const lastWordIndexRef = useRef<number>(-1);
  const silkGlowPulseRef = useRef<number>(0);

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
        fadeAlphaRef.current = 0.2;
      } else {
        fadeAlphaRef.current = Math.min(1.0, fadeAlphaRef.current + dt * 3.2);
      }

      // Check new word arrival -> trigger next pose & silk glow pulse
      if (activeWordIndex !== lastWordIndexRef.current) {
        lastWordIndexRef.current = activeWordIndex;
        currentPoseIdxRef.current = targetPoseIdxRef.current;
        targetPoseIdxRef.current = (targetPoseIdxRef.current + 1) % SPIDER_POSES.length;
        poseTransitionRef.current = 0;
        silkGlowPulseRef.current = 1.0;
      }

      // Progress pose transition (lerp over ~240ms)
      poseTransitionRef.current = Math.min(1.0, poseTransitionRef.current + dt * 4.16);
      silkGlowPulseRef.current = Math.max(0, silkGlowPulseRef.current - dt * 2.5);

      ctx.globalAlpha = fadeAlphaRef.current;

      const words = activeLine?.words || [];
      const count = words.length;

      // ── Radial Word Node Layout ──
      const nodes: WordNode[] = [];
      const innerRadius = Math.max(105, minDimension * 0.27);
      const outerRadius = Math.max(175, minDimension * 0.44);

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

          // Radiating silk-strand glow on arrival
          if (isCurrentSpoke && silkGlowPulseRef.current > 0.05) {
            ctx.strokeStyle = `rgba(255, 255, 255, ${0.4 * silkGlowPulseRef.current})`;
            ctx.lineWidth = 4.0;
            ctx.beginPath();
            ctx.moveTo(centerX, centerY);
            ctx.lineTo(node.x, node.y);
            ctx.stroke();
          }

          ctx.strokeStyle = isCurrentSpoke
            ? 'rgba(255, 255, 255, 0.85)'
            : 'rgba(255, 255, 255, 0.22)';
          ctx.lineWidth = isCurrentSpoke ? 1.8 : 1.0;

          ctx.beginPath();
          ctx.moveTo(centerX, centerY);
          ctx.lineTo(
            centerX + (node.x - centerX) * spokeProgress,
            centerY + (node.y - centerY) * spokeProgress
          );
          ctx.stroke();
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

          ctx.strokeStyle = isCurrentSegment
            ? 'rgba(255, 255, 255, 0.90)'
            : 'rgba(255, 255, 255, 0.26)';
          ctx.lineWidth = isCurrentSegment ? 2.0 : 1.1;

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
        }
      }

      // ── 2. Sculpted Geometric White Spider (Scaled ~1.7x Larger) ──
      ctx.save();
      ctx.translate(centerX, centerY);

      // Spider dynamic scale (~1.7x baseline)
      const spiderScale = Math.max(1.5, Math.min(2.1, minDimension / 360));
      ctx.scale(spiderScale, spiderScale);

      // Interpolate between current and target pose (smoothstep easing)
      const pT = poseTransitionRef.current;
      const easeT = pT * pT * (3 - 2 * pT);
      const poseA = SPIDER_POSES[currentPoseIdxRef.current];
      const poseB = SPIDER_POSES[targetPoseIdxRef.current];

      // Base angles for 8 articulated legs
      const legBaseConfigs = [
        // Left legs (top to bottom)
        { baseAngle: Math.PI * 0.78, baseReach: 32 },
        { baseAngle: Math.PI * 0.94, baseReach: 36 },
        { baseAngle: Math.PI * 1.10, baseReach: 34 },
        { baseAngle: Math.PI * 1.25, baseReach: 28 },
        // Right legs (top to bottom)
        { baseAngle: Math.PI * 0.22, baseReach: 32 },
        { baseAngle: Math.PI * 0.06, baseReach: 36 },
        { baseAngle: -Math.PI * 0.10, baseReach: 34 },
        { baseAngle: -Math.PI * 0.25, baseReach: 28 },
      ];

      ctx.strokeStyle = '#FFFFFF';
      ctx.lineWidth = 1.6;
      ctx.lineCap = 'round';
      ctx.lineJoin = 'round';

      legBaseConfigs.forEach((leg, lIdx) => {
        const bend =
          poseA.bendMod[lIdx] * (1 - easeT) + poseB.bendMod[lIdx] * easeT;
        const reachMultiplier =
          poseA.reachMod[lIdx] * (1 - easeT) + poseB.reachMod[lIdx] * easeT;
        const angleOff =
          poseA.angleOffset[lIdx] * (1 - easeT) + poseB.angleOffset[lIdx] * easeT;

        const effectiveBase = leg.baseAngle + angleOff;
        const totalReach = leg.baseReach * reachMultiplier;

        // Articulated 2-segment leg with sharp angled knee and needle tip
        const jointDist = 8.5;
        const jointX = Math.cos(effectiveBase) * jointDist;
        const jointY = Math.sin(effectiveBase) * jointDist;

        const kneeAngle = effectiveBase + (lIdx < 4 ? -0.45 : 0.45) + bend;
        const kneeLength = totalReach * 0.58;
        const kneeX = jointX + Math.cos(kneeAngle) * kneeLength;
        const kneeY = jointY + Math.sin(kneeAngle) * kneeLength;

        const tipAngle = effectiveBase + (lIdx < 4 ? 0.35 : -0.35) - bend * 0.7;
        const tipLength = totalReach * 0.65;
        const tipX = kneeX + Math.cos(tipAngle) * tipLength;
        const tipY = kneeY + Math.sin(tipAngle) * tipLength;

        ctx.beginPath();
        ctx.moveTo(jointX, jointY);
        ctx.lineTo(kneeX, kneeY);
        ctx.lineTo(tipX, tipY);
        ctx.stroke();

        // Needle tip highlight
        ctx.fillStyle = '#FFFFFF';
        ctx.beginPath();
        ctx.arc(tipX, tipY, 0.9, 0, Math.PI * 2);
        ctx.fill();
      });

      // Spider Body: Cephalothorax, Chelicerae Fangs, and Tapered Abdomen
      ctx.fillStyle = '#FFFFFF';

      // 1. Sculpted Tapered Abdomen (rear shield tapering to fine spinneret)
      ctx.beginPath();
      ctx.moveTo(0, 4);
      ctx.bezierCurveTo(-9.5, 6, -11, 16, 0, 24); // Left curve to point
      ctx.bezierCurveTo(11, 16, 9.5, 6, 0, 4);   // Right curve to point
      ctx.closePath();
      ctx.fill();

      // Negative-Space Center Slit on Abdomen
      ctx.strokeStyle = '#090A0E';
      ctx.lineWidth = 1.4;
      ctx.beginPath();
      ctx.moveTo(0, 8);
      ctx.lineTo(0, 19);
      ctx.stroke();

      // 2. Round Muscular Cephalothorax (Head)
      ctx.fillStyle = '#FFFFFF';
      ctx.beginPath();
      ctx.arc(0, -6, 6.8, 0, Math.PI * 2);
      ctx.fill();

      // 3. Sharp Chelicerae / Glowing Fangs
      ctx.beginPath();
      ctx.moveTo(-3, -12);
      ctx.lineTo(-1.2, -16.5);
      ctx.lineTo(0, -12);
      ctx.lineTo(1.2, -16.5);
      ctx.lineTo(3, -12);
      ctx.closePath();
      ctx.fill();

      // 4. Glowing Red/White Eyes
      ctx.fillStyle = '#090A0E';
      ctx.beginPath();
      ctx.arc(-2.4, -7.5, 1.2, 0, Math.PI * 2);
      ctx.arc(2.4, -7.5, 1.2, 0, Math.PI * 2);
      ctx.fill();

      ctx.fillStyle = '#FFFFFF';
      ctx.beginPath();
      ctx.arc(-2.4, -7.5, 0.5, 0, Math.PI * 2);
      ctx.arc(2.4, -7.5, 0.5, 0, Math.PI * 2);
      ctx.fill();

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
          glowGrad.addColorStop(0, 'rgba(255, 255, 255, 0.98)');
          glowGrad.addColorStop(0.35, 'rgba(254, 215, 170, 0.55)');
          glowGrad.addColorStop(1, 'rgba(254, 215, 170, 0)');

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

        // Word Text with Active Growth (1.0 -> 1.35x)
        ctx.save();
        ctx.textAlign = 'center';
        ctx.textBaseline = 'middle';

        const labelDist = isCurrent ? 24 : 18;
        const lx = node.x + Math.cos(node.angle) * labelDist;
        const ly = node.y + Math.sin(node.angle) * labelDist;

        if (isCurrent) {
          const popScale = 1.0 + Math.sin(Math.min(1, wordProgress) * Math.PI) * 0.35;
          const fontSize = Math.round(22 * popScale);
          ctx.font = `bold ${fontSize}px system-ui, -apple-system, sans-serif`;

          ctx.shadowColor = 'rgba(255, 255, 255, 0.85)';
          ctx.shadowBlur = 16;
          ctx.fillStyle = '#FFFFFF';
          ctx.fillText(node.text, lx, ly);

          ctx.shadowBlur = 0;
          ctx.fillText(node.text, lx, ly);
        } else if (isPast) {
          const fontSize = Math.round(16 * 0.78);
          ctx.font = `500 ${fontSize}px system-ui, -apple-system, sans-serif`;
          ctx.fillStyle = 'rgba(255, 255, 255, 0.45)';
          ctx.fillText(node.text, lx, ly);
        } else if (isFuture) {
          const fontSize = 12;
          ctx.font = `400 ${fontSize}px system-ui, -apple-system, sans-serif`;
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
  }, [activeSnapshot]);

  return (
    <div className={`relative w-full h-full flex items-center justify-center overflow-hidden ${className || ''}`}>
      <canvas
        ref={canvasRef}
        className="w-full h-full block select-none pointer-events-none"
      />
    </div>
  );
};
