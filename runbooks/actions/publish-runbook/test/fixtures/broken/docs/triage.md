# Triage

See [the missing page](missing.md).

## Diagnosis

1. Errors are low {#low .check}

   ```check
   post: /admin/restart
   template: http-error-ratio
   pass: < 0.01
   ```
