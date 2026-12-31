// Static PID 1 for the Linux HIP SQLite comparison.
#include <fcntl.h>
#include <stdio.h>
#include <sys/reboot.h>
#include <sys/utsname.h>
#include <sys/wait.h>
#include <unistd.h>

int main(void)
{
    struct utsname u;
    int status = 1;

    setbuf(stdout, NULL);
    if (!uname(&u))
        printf("VM_KERNEL %s %s\n", u.release, u.machine);
    pid_t pid = fork();
    if (pid == 0) {
        int fd = open("/input.sql", O_RDONLY);
        if (fd < 0 || dup2(fd, 0) < 0)
            _exit(3);
        execl("/sqlite", "sqlite", "-batch", "-bail", ":memory:", (char *)NULL);
        _exit(2);
    }
    if (pid > 0 && waitpid(pid, &status, 0) == pid && status == 0)
        puts("GPUCC_VM_BOOT_OK");
    else
        printf("VM_FAIL %d\n", status);
    reboot(RB_AUTOBOOT);
    for (;;)
        pause();
}
