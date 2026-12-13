-- The image-build selftest's migrations (release-hub-1 3.2): 0000 is additive,
-- this one expand-contract (a NOT NULL on a table the diff does not create),
-- so the build's class is expand-contract. Changing them changes the selftest.
ALTER TABLE "selftest_legacy" ALTER COLUMN "name" SET NOT NULL;
