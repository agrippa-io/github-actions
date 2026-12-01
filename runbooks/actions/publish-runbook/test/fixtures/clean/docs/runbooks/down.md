---
severity: critical
lastReviewed: 2026-12-01
escalation: { team: platform, after: 15m }
---

# Down

## Symptoms

- The service answers nothing.

## Likely causes

- The process crashed.

## Diagnosis

1. Check the [spare procedure](spare.md). {#spare}

## Mitigation

1. Restart the pod. {#restart}

   ```bash
   kubectl rollout restart deploy/node-demo
   ```
