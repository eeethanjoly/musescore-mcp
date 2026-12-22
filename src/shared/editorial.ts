/** Persisted summaries contain no music, source credits, or opaque source archives. */
export interface ScoreCredits { title: string; subtitle: string; composer: string; arranger: string; copyright: string }
export interface EditorialProfile {
  id: string; name: string; version: number; predecessorId: string | null; createdAt: string;
  ruleVersion: string; styleFieldCount: number; fontNames: string[]; limitations: string[]; notes: string;
}
export interface CompiledEditorialProfile {
  summary: EditorialProfile; styleXml: string; headerFramesXml: string[]; styleFieldNames: string[];
}
export interface EditorialSettings {
  projectId: string; revision: number; sourceVersion: string; credits: ScoreCredits;
  styleOverrides: Record<string, string>; preserveLocalLayout: true;
}
export interface EditorialDifference { path: string; kind: 'added' | 'removed' | 'changed'; before: string | null; after: string | null }
export interface EditorialHeaderLayout {
  rule: 'stacked-header-1' | 'compact-header-1'; units: 'millimetres-and-points'; widthMm: number; heightMm: number;
  titleFontPt: number; titleLines: string[]; subtitleFontPt: number; subtitleLines: string[];
  creditFontPt: number; composerLines: string[]; arrangerLines: string[];
  widthMethod: 'conservative-character-estimate'; reference: string;
}
/** Exact ordered XML identity outside declared editorial scopes. It is not visual or musical interpretation. */
export interface EditorialComparison {
  ruleVersion: string; safe: boolean; reviewRequired: boolean; comparedNodeCount: number;
  differences: EditorialDifference[]; differencesTruncated: boolean; allowedScopes: string[];
  coverage: { method: 'ordered-xml-identity'; elementCounts: Record<string, number>; testedFeatures: string[]; unknownElements: string[]; preservedArchiveEntries: string[] };
  limitations: string[];
  headerLayout?: EditorialHeaderLayout;
}
export interface EditorialRun {
  id: string; projectId: string; sourceVersion: string; profileId: string; profileVersion: number; createdAt: string;
  state: 'review' | 'blocked' | 'promoted' | 'conflict' | 'interrupted'; credits: ScoreCredits;
  styleOverrides: Record<string, string>; comparison: EditorialComparison; warnings: string[];
  candidateVersion: string | null; adoptedVersion: string | null; message: string;
}
export interface EditorialState { profiles: EditorialProfile[]; runs: EditorialRun[]; settings: EditorialSettings[] }

/** Only scalar page geometry can override the imported global style. Local element offsets and breaks remain untouched. */
export const EDITORIAL_STYLE_OVERRIDES: Readonly<Record<string, { label: string; min: number; max: number }>> = Object.freeze({
  pageWidth: { label: 'Largeur de page (pouces)', min: 3, max: 30 },
  pageHeight: { label: 'Hauteur de page (pouces)', min: 3, max: 30 },
  pagePrintableWidth: { label: 'Largeur imprimable (pouces)', min: 1, max: 29 },
  pageEvenLeftMargin: { label: 'Marge gauche paire (pouces)', min: 0, max: 5 },
  pageOddLeftMargin: { label: 'Marge gauche impaire (pouces)', min: 0, max: 5 },
  pageEvenTopMargin: { label: 'Marge haute paire (pouces)', min: 0, max: 5 },
  pageEvenBottomMargin: { label: 'Marge basse paire (pouces)', min: 0, max: 5 },
  pageOddTopMargin: { label: 'Marge haute impaire (pouces)', min: 0, max: 5 },
  pageOddBottomMargin: { label: 'Marge basse impaire (pouces)', min: 0, max: 5 },
  spatium: { label: 'Espace de portée (mm)', min: 0.8, max: 4 },
  minSystemDistance: { label: 'Distance minimum entre systèmes', min: 0, max: 100 },
  maxSystemDistance: { label: 'Distance maximum entre systèmes', min: 0, max: 100 },
});
