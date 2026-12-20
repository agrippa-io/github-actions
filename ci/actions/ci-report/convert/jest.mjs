import { convertJestLike } from './jestLike.mjs'

export const convertJest = (report, opts = {}) => convertJestLike(report, { ...opts, kind: 'Jest' })
