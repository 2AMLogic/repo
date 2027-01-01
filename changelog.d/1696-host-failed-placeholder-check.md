- `install.sh --host` now stops, in a preview and in an apply, when it cannot
  search a payload file for template placeholders. A search that failed used
  to count as "no placeholder"; rendering then replaced the token with the
  default name, so `REPO` could be published in the version tree every linked
  consumer reads. Hosting now copies each payload file as it is and searches
  the staged copy once for every token. A hosted tree has the same bytes and
  modes as before, and staging one takes 178 `grep` calls where it took 700
  (#1696).
