#include <stdio.h>
#include <stdlib.h>
#include <libproc.h>
#include <sys/proc_info.h>
int main(int argc, char **argv) {
    if (argc != 2) return 2;
    int pid=atoi(argv[1]);
    struct proc_bsdinfo info;
    if (pid<=0 || proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info)) != sizeof(info)) return 3;
    printf("%llu.%06llu\n", (unsigned long long)info.pbi_start_tvsec,(unsigned long long)info.pbi_start_tvusec);
    return 0;
}
