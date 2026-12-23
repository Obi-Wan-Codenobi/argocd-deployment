# To do

This repo is public. Never commit a secret, a filled-in `.env` file or a database
dump here.

## Turn on the portfolio studio

The commands are in the [README](README.md#portfolio-website).

- [ ] Choose a studio password of 12 or more characters and save it in a password
      manager.
- [ ] Create `portfolio-secrets` in the `prod` namespace.
- [ ] Annotate it so Argo CD leaves it alone.
- [ ] Check that `kubectl describe secret portfolio-secrets -n prod` lists
      `DATABASE_URL`, `POSTGRES_PASSWORD`, `STUDIO_PASSWORD` and `STUDIO_SECRET`.
- [ ] Check that `kubectl get pods,pvc -n prod` shows `portfolio-db-0` ready and its
      volume bound.
- [ ] Restart the site.
- [ ] Sign in at https://kadesingleton.com/studio.
- [ ] In a private window, open a few pages, then look for that visit in the studio.
- [ ] Create a link in the studio, click it, and check that the click is counted.

## Later

- [ ] Back the database up on a schedule. Nothing does yet.
- [ ] Decide whether visitors from the EU need a consent prompt before
      fingerprinting.
- [ ] Move to a hosted Postgres on AWS, if the cluster one stops being enough.
