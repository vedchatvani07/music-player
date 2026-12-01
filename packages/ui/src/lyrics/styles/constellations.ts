export interface ConstellationDef {
  id: string;
  name: string; // e.g. "CYGNUS"
  subtitle: string; // e.g. "Swan"
  stars: Array<{ x: number; y: number }>; // normalized 0.14–0.86 (safe viewport padding)
  edges: Array<[number, number]>; // 0-based star index pairs forming the real astronomical silhouette
}

export const REAL_CONSTELLATIONS: ConstellationDef[] = [
  // ── Short (3–5 stars) ────────────────────────────────────────────────────────
  {
    id: 'crux',
    name: 'CRUX',
    subtitle: 'Southern Cross',
    stars: [
      { x: 0.5, y: 0.22 }, // Acrux / Gacrux axis
      { x: 0.5, y: 0.78 },
      { x: 0.32, y: 0.46 }, // Mimosa / delta axis
      { x: 0.68, y: 0.46 },
      { x: 0.58, y: 0.58 }, // Epsilon Crucis
    ],
    edges: [
      [0, 1],
      [2, 3],
      [0, 2],
      [2, 1],
      [1, 3],
      [3, 0],
    ],
  },
  {
    id: 'fornax',
    name: 'FORNAX',
    subtitle: 'Furnace',
    stars: [
      { x: 0.3, y: 0.35 },
      { x: 0.44, y: 0.42 },
      { x: 0.58, y: 0.52 },
      { x: 0.7, y: 0.65 },
    ],
    edges: [
      [0, 1],
      [1, 2],
      [2, 3],
    ],
  },
  {
    id: 'indus',
    name: 'INDUS',
    subtitle: 'Indian',
    stars: [
      { x: 0.35, y: 0.25 },
      { x: 0.42, y: 0.45 },
      { x: 0.58, y: 0.55 },
      { x: 0.65, y: 0.75 },
    ],
    edges: [
      [0, 1],
      [1, 2],
      [2, 3],
    ],
  },
  {
    id: 'equuleus',
    name: 'EQUULEUS',
    subtitle: 'Little Horse',
    stars: [
      { x: 0.42, y: 0.32 },
      { x: 0.58, y: 0.32 },
      { x: 0.64, y: 0.62 },
      { x: 0.36, y: 0.62 },
    ],
    edges: [
      [0, 1],
      [1, 2],
      [2, 3],
      [3, 0],
    ],
  },
  {
    id: 'leo_minor',
    name: 'LEO MINOR',
    subtitle: 'Lion Cub',
    stars: [
      { x: 0.32, y: 0.52 },
      { x: 0.5, y: 0.35 },
      { x: 0.62, y: 0.52 },
      { x: 0.75, y: 0.44 },
    ],
    edges: [
      [0, 1],
      [1, 2],
      [2, 0],
      [2, 3],
    ],
  },
  {
    id: 'corvus',
    name: 'CORVUS',
    subtitle: 'Crow',
    stars: [
      { x: 0.38, y: 0.34 },
      { x: 0.62, y: 0.34 },
      { x: 0.66, y: 0.64 },
      { x: 0.34, y: 0.6 },
      { x: 0.75, y: 0.72 },
    ],
    edges: [
      [0, 1],
      [1, 2],
      [2, 3],
      [3, 0],
      [2, 4],
    ],
  },
  {
    id: 'delphinus',
    name: 'DELPHINUS',
    subtitle: 'Dolphin',
    stars: [
      { x: 0.45, y: 0.3 },
      { x: 0.58, y: 0.38 },
      { x: 0.52, y: 0.52 },
      { x: 0.39, y: 0.44 },
      { x: 0.32, y: 0.68 },
    ],
    edges: [
      [0, 1],
      [1, 2],
      [2, 3],
      [3, 0],
      [2, 4],
    ],
  },
  {
    id: 'dorado',
    name: 'DORADO',
    subtitle: 'Swordfish',
    stars: [
      { x: 0.26, y: 0.48 },
      { x: 0.4, y: 0.36 },
      { x: 0.55, y: 0.52 },
      { x: 0.68, y: 0.4 },
      { x: 0.8, y: 0.54 },
    ],
    edges: [
      [0, 1],
      [1, 2],
      [2, 3],
      [3, 4],
    ],
  },
  {
    id: 'hydrus',
    name: 'HYDRUS',
    subtitle: 'Lesser Water Snake',
    stars: [
      { x: 0.32, y: 0.28 },
      { x: 0.48, y: 0.36 },
      { x: 0.44, y: 0.54 },
      { x: 0.6, y: 0.62 },
      { x: 0.74, y: 0.72 },
    ],
    edges: [
      [0, 1],
      [1, 2],
      [2, 3],
      [3, 4],
    ],
  },

  // ── Medium (6–9 stars) ──────────────────────────────────────────────────────
  {
    id: 'corona_australis',
    name: 'CORONA AUSTRALIS',
    subtitle: 'Southern Crown',
    stars: [
      { x: 0.28, y: 0.54 },
      { x: 0.35, y: 0.64 },
      { x: 0.45, y: 0.68 },
      { x: 0.55, y: 0.68 },
      { x: 0.65, y: 0.64 },
      { x: 0.72, y: 0.54 },
      { x: 0.5, y: 0.5 },
    ],
    edges: [
      [0, 1],
      [1, 2],
      [2, 3],
      [3, 4],
      [4, 5],
    ],
  },
  {
    id: 'corona_borealis',
    name: 'CORONA BOREALIS',
    subtitle: 'Northern Crown',
    stars: [
      { x: 0.26, y: 0.46 },
      { x: 0.34, y: 0.58 },
      { x: 0.44, y: 0.64 },
      { x: 0.5, y: 0.66 },
      { x: 0.56, y: 0.64 },
      { x: 0.66, y: 0.58 },
      { x: 0.74, y: 0.46 },
    ],
    edges: [
      [0, 1],
      [1, 2],
      [2, 3],
      [3, 4],
      [4, 5],
      [5, 6],
    ],
  },
  {
    id: 'crater',
    name: 'CRATER',
    subtitle: 'Cup',
    stars: [
      { x: 0.32, y: 0.34 },
      { x: 0.68, y: 0.34 },
      { x: 0.62, y: 0.58 },
      { x: 0.38, y: 0.58 },
      { x: 0.5, y: 0.58 },
      { x: 0.5, y: 0.74 },
      { x: 0.42, y: 0.74 },
    ],
    edges: [
      [0, 1],
      [1, 2],
      [2, 3],
      [3, 0],
      [4, 5],
      [5, 6],
    ],
  },
  {
    id: 'cygnus',
    name: 'CYGNUS',
    subtitle: 'Swan',
    stars: [
      { x: 0.5, y: 0.2 }, // Deneb
      { x: 0.5, y: 0.5 }, // Sadr (center)
      { x: 0.5, y: 0.8 }, // Albireo (head)
      { x: 0.24, y: 0.46 }, // Wing left
      { x: 0.76, y: 0.46 }, // Wing right
      { x: 0.16, y: 0.42 }, // Outer wing left
      { x: 0.84, y: 0.42 }, // Outer wing right
    ],
    edges: [
      [0, 1],
      [1, 2],
      [3, 1],
      [1, 4],
      [5, 3],
      [4, 6],
    ],
  },
  {
    id: 'grus',
    name: 'GRUS',
    subtitle: 'Crane',
    stars: [
      { x: 0.5, y: 0.18 },
      { x: 0.48, y: 0.36 },
      { x: 0.46, y: 0.54 },
      { x: 0.58, y: 0.62 },
      { x: 0.28, y: 0.46 },
      { x: 0.18, y: 0.42 },
      { x: 0.68, y: 0.72 },
      { x: 0.78, y: 0.8 },
    ],
    edges: [
      [0, 1],
      [1, 2],
      [2, 3],
      [2, 4],
      [4, 5],
      [3, 6],
      [6, 7],
    ],
  },
  {
    id: 'horologium',
    name: 'HOROLOGIUM',
    subtitle: 'Pendulum Clock',
    stars: [
      { x: 0.46, y: 0.22 },
      { x: 0.54, y: 0.22 },
      { x: 0.5, y: 0.34 },
      { x: 0.5, y: 0.54 },
      { x: 0.44, y: 0.72 },
      { x: 0.56, y: 0.72 },
    ],
    edges: [
      [0, 1],
      [0, 2],
      [1, 2],
      [2, 3],
      [3, 4],
      [3, 5],
    ],
  },
  {
    id: 'lacerta',
    name: 'LACERTA',
    subtitle: 'Lizard',
    stars: [
      { x: 0.36, y: 0.22 },
      { x: 0.44, y: 0.34 },
      { x: 0.38, y: 0.48 },
      { x: 0.52, y: 0.56 },
      { x: 0.46, y: 0.68 },
      { x: 0.58, y: 0.76 },
      { x: 0.64, y: 0.82 },
    ],
    edges: [
      [0, 1],
      [1, 2],
      [2, 3],
      [3, 4],
      [4, 5],
      [5, 6],
    ],
  },
  {
    id: 'leo',
    name: 'LEO',
    subtitle: 'Lion',
    stars: [
      { x: 0.72, y: 0.32 }, // Regulus
      { x: 0.66, y: 0.22 },
      { x: 0.56, y: 0.26 },
      { x: 0.54, y: 0.38 }, // Algieba
      { x: 0.46, y: 0.48 },
      { x: 0.46, y: 0.64 },
      { x: 0.24, y: 0.64 }, // Denebola
      { x: 0.18, y: 0.52 },
      { x: 0.38, y: 0.48 },
    ],
    edges: [
      [0, 1],
      [1, 2],
      [2, 3],
      [3, 4],
      [4, 5],
      [5, 6],
      [6, 7],
      [7, 8],
      [8, 4],
    ],
  },
  {
    id: 'lepus',
    name: 'LEPUS',
    subtitle: 'Hare',
    stars: [
      { x: 0.4, y: 0.24 }, // Ears
      { x: 0.52, y: 0.22 },
      { x: 0.44, y: 0.38 }, // Head
      { x: 0.56, y: 0.38 },
      { x: 0.36, y: 0.54 }, // Body
      { x: 0.64, y: 0.54 },
      { x: 0.4, y: 0.72 }, // Legs
      { x: 0.6, y: 0.72 },
    ],
    edges: [
      [0, 2],
      [1, 3],
      [2, 3],
      [2, 4],
      [3, 5],
      [4, 6],
      [5, 7],
      [6, 7],
    ],
  },
  {
    id: 'libra',
    name: 'LIBRA',
    subtitle: 'Balance',
    stars: [
      { x: 0.5, y: 0.3 }, // Top fulcrum
      { x: 0.32, y: 0.44 }, // Left scale beam
      { x: 0.68, y: 0.44 }, // Right scale beam
      { x: 0.4, y: 0.68 }, // Left pan
      { x: 0.6, y: 0.68 }, // Right pan
      { x: 0.5, y: 0.52 }, // Center support
    ],
    edges: [
      [0, 1],
      [0, 2],
      [1, 3],
      [2, 4],
      [1, 5],
      [2, 5],
    ],
  },
  {
    id: 'lupus',
    name: 'LUPUS',
    subtitle: 'Wolf',
    stars: [
      { x: 0.34, y: 0.28 },
      { x: 0.42, y: 0.22 },
      { x: 0.5, y: 0.34 },
      { x: 0.58, y: 0.44 },
      { x: 0.66, y: 0.56 },
      { x: 0.56, y: 0.7 },
      { x: 0.42, y: 0.68 },
      { x: 0.36, y: 0.52 },
    ],
    edges: [
      [0, 1],
      [1, 2],
      [2, 3],
      [3, 4],
      [4, 5],
      [5, 6],
      [6, 7],
      [7, 2],
    ],
  },

  // ── Long (10+ stars) ────────────────────────────────────────────────────────
  {
    id: 'draco',
    name: 'DRACO',
    subtitle: 'Dragon',
    stars: [
      { x: 0.28, y: 0.24 }, // Head diamond
      { x: 0.38, y: 0.2 },
      { x: 0.42, y: 0.3 },
      { x: 0.32, y: 0.34 },
      { x: 0.46, y: 0.42 }, // Neck & winding coils
      { x: 0.58, y: 0.38 },
      { x: 0.68, y: 0.46 },
      { x: 0.72, y: 0.58 },
      { x: 0.62, y: 0.68 },
      { x: 0.48, y: 0.68 },
      { x: 0.36, y: 0.74 },
      { x: 0.24, y: 0.78 }, // Tail tip
    ],
    edges: [
      [0, 1],
      [1, 2],
      [2, 3],
      [3, 0],
      [2, 4],
      [4, 5],
      [5, 6],
      [6, 7],
      [7, 8],
      [8, 9],
      [9, 10],
      [10, 11],
    ],
  },
  {
    id: 'eridanus',
    name: 'ERIDANUS',
    subtitle: 'Mythical River',
    stars: [
      { x: 0.68, y: 0.2 }, // Cursa (near Orion)
      { x: 0.58, y: 0.26 },
      { x: 0.52, y: 0.36 },
      { x: 0.62, y: 0.44 },
      { x: 0.66, y: 0.54 },
      { x: 0.54, y: 0.58 },
      { x: 0.42, y: 0.54 },
      { x: 0.34, y: 0.62 },
      { x: 0.36, y: 0.72 },
      { x: 0.46, y: 0.76 },
      { x: 0.56, y: 0.74 },
      { x: 0.64, y: 0.8 },
      { x: 0.72, y: 0.84 }, // Achernar (southern end)
    ],
    edges: [
      [0, 1],
      [1, 2],
      [2, 3],
      [3, 4],
      [4, 5],
      [5, 6],
      [6, 7],
      [7, 8],
      [8, 9],
      [9, 10],
      [10, 11],
      [11, 12],
    ],
  },
  {
    id: 'gemini',
    name: 'GEMINI',
    subtitle: 'Twins',
    stars: [
      { x: 0.38, y: 0.22 }, // Castor (Twin 1 Head)
      { x: 0.62, y: 0.22 }, // Pollux (Twin 2 Head)
      { x: 0.4, y: 0.36 }, // Twin 1 Shoulders
      { x: 0.6, y: 0.36 }, // Twin 2 Shoulders
      { x: 0.36, y: 0.52 }, // Twin 1 Torso
      { x: 0.64, y: 0.52 }, // Twin 2 Torso
      { x: 0.32, y: 0.68 }, // Twin 1 Knees
      { x: 0.68, y: 0.68 }, // Twin 2 Knees
      { x: 0.26, y: 0.8 }, // Twin 1 Left Foot
      { x: 0.38, y: 0.8 }, // Twin 1 Right Foot
      { x: 0.62, y: 0.8 }, // Twin 2 Left Foot
      { x: 0.74, y: 0.8 }, // Twin 2 Right Foot
    ],
    edges: [
      [0, 1],
      [0, 2],
      [1, 3],
      [2, 3],
      [2, 4],
      [3, 5],
      [4, 6],
      [5, 7],
      [6, 8],
      [6, 9],
      [7, 10],
      [7, 11],
    ],
  },
  {
    id: 'hercules',
    name: 'HERCULES',
    subtitle: 'Hercules',
    stars: [
      { x: 0.44, y: 0.42 }, // Keystone trapezoid center
      { x: 0.56, y: 0.42 },
      { x: 0.6, y: 0.58 },
      { x: 0.4, y: 0.58 },
      { x: 0.32, y: 0.3 }, // Left arm
      { x: 0.22, y: 0.24 },
      { x: 0.68, y: 0.3 }, // Right arm
      { x: 0.78, y: 0.24 },
      { x: 0.3, y: 0.72 }, // Left leg
      { x: 0.22, y: 0.8 },
      { x: 0.7, y: 0.72 }, // Right leg
      { x: 0.78, y: 0.8 },
    ],
    edges: [
      [0, 1],
      [1, 2],
      [2, 3],
      [3, 0],
      [0, 4],
      [4, 5],
      [1, 6],
      [6, 7],
      [3, 8],
      [8, 9],
      [2, 10],
      [10, 11],
    ],
  },
  {
    id: 'hydra',
    name: 'HYDRA',
    subtitle: 'Water Snake',
    stars: [
      { x: 0.22, y: 0.38 }, // Pentagon head
      { x: 0.28, y: 0.32 },
      { x: 0.36, y: 0.34 },
      { x: 0.34, y: 0.44 },
      { x: 0.26, y: 0.46 },
      { x: 0.44, y: 0.48 }, // Alphard (heart) & undulating body
      { x: 0.52, y: 0.42 },
      { x: 0.6, y: 0.46 },
      { x: 0.66, y: 0.56 },
      { x: 0.58, y: 0.66 },
      { x: 0.68, y: 0.72 },
      { x: 0.76, y: 0.7 },
      { x: 0.84, y: 0.76 }, // Tail tip
    ],
    edges: [
      [0, 1],
      [1, 2],
      [2, 3],
      [3, 4],
      [4, 0],
      [2, 5],
      [5, 6],
      [6, 7],
      [7, 8],
      [8, 9],
      [9, 10],
      [10, 11],
      [11, 12],
    ],
  },
];
