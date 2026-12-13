/* Appended to libfaketime.c at build time.
 * Some launchers (pg_ctlcluster, sudo, systemd-style wrappers) start processes with a
 * clean environment. Those processes still get libfaketime via /etc/ld.so.preload, but
 * without chronos' settings they would use real time and libfaketime's shared memory,
 * which crashes forked children (Postgres backends). Fill in the defaults before
 * libfaketime initialises; anything already set in the environment wins. */
static void __attribute__((constructor(101))) chronos_defaults(void)
{
  setenv("FAKETIME_TIMESTAMP_FILE", "/chronos/clock", 0);
  setenv("FAKETIME_NO_CACHE", "1", 0);
  setenv("FAKETIME_DISABLE_SHM", "1", 0);
  setenv("FAKETIME_SKIP_CMDS", "chronos-py", 0);
}
