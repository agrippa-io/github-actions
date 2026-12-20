import { convertJestLike } from './jestLike.mjs'

export const convertVitest = (report, opts = {}) => convertJestLike(report, { ...opts, kind: 'Vitest' })
