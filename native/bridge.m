// Chrome Native Messaging transport only. No listener on TCP, no meeting
// actions, no storage. The app and its paired helper each verify the peer.
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#include <libproc.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <fcntl.h>
#include <unistd.h>
#include <poll.h>
#include <errno.h>

static bool socket_address(struct sockaddr_un *addr) {
    char dir[PATH_MAX];
    size_t n = confstr(_CS_DARWIN_USER_TEMP_DIR, dir, sizeof dir);
    struct stat info;
    if (!n || n > sizeof dir || stat(dir, &info) || info.st_uid != geteuid()
        || !S_ISDIR(info.st_mode) || (info.st_mode & 0077)) return false;
    memset(addr,0,sizeof *addr);
    addr->sun_len = sizeof *addr;
    addr->sun_family = AF_UNIX;
    int count = snprintf(addr->sun_path,sizeof addr->sun_path,"%s/tape-chrome.sock",dir);
    return count > 0 && (size_t)count < sizeof addr->sun_path;
}

static bool paired(int fd, NSString *binary) {
    uid_t uid;
    gid_t gid;
    pid_t pid = 0;
    socklen_t len = sizeof pid;
    char peer[PROC_PIDPATHINFO_MAXSIZE], own[PROC_PIDPATHINFO_MAXSIZE];
    if (getpeereid(fd,&uid,&gid) || uid != geteuid()
        || getsockopt(fd,SOL_LOCAL,LOCAL_PEERPID,&pid,&len) || pid <= 0
        || proc_pidpath(pid,peer,sizeof peer) <= 0 || proc_pidpath(getpid(),own,sizeof own) <= 0) return false;
    NSString *expected = [[@(own) stringByDeletingLastPathComponent] stringByAppendingPathComponent:binary];
    return [expected isEqualToString:@(peer)];
}

#ifdef TAPE_NATIVE_HOST
static bool chrome_parent(void) {
    SecCodeRef code = NULL;
    SecRequirementRef requirement = NULL;
    pid_t parent = getppid();
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:@(parent) forKey:(__bridge NSString *)kSecGuestAttributePid];
    CFStringRef rule = CFSTR("anchor apple generic and identifier \"com.google.Chrome\" and certificate leaf[subject.OU] = \"EQHXZ8M8AV\"");
    bool trusted = parent > 1
        && SecCodeCopyGuestWithAttributes(NULL,(__bridge CFDictionaryRef)attrs,kSecCSDefaultFlags,&code) == errSecSuccess
        && SecRequirementCreateWithString(rule,kSecCSDefaultFlags,&requirement) == errSecSuccess
        && SecCodeCheckValidity(code,kSecCSDefaultFlags,requirement) == errSecSuccess
        && getppid() == parent;
    if (code) CFRelease(code);
    if (requirement) CFRelease(requirement);
    return trusted;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        struct sockaddr_un addr;
        if (argc < 2 || strcmp(argv[1],"chrome-extension://aimbokoelmpgkedcdpiemkobebllelkj/")
            || !chrome_parent() || !socket_address(&addr)) return 1;
        int fd = socket(AF_UNIX,SOCK_STREAM,0);
        if (fd < 0 || connect(fd,(struct sockaddr *)&addr,sizeof addr) || !paired(fd,@"Tape")) return 1;
        struct pollfd pair[] = {{STDIN_FILENO,POLLIN,0}, {fd,POLLIN,0}};
        signal(SIGPIPE,SIG_IGN);
        uint8_t data[16384];
        while (poll(pair,2,-1) > 0) {
            for (int i = 0; i < 2; i++) {
                if (!pair[i].revents) continue;
                ssize_t n = read(pair[i].fd,data,sizeof data);
                if (n <= 0) return 0;
                ssize_t pos = 0;
                while (pos < n) {
                    ssize_t part = write(i ? STDOUT_FILENO : fd,data+pos,n-pos);
                    if (part <= 0) return 0;
                    pos += part;
                }
            }
        }
        return 0;
    }
}
#else
static int listener = -1, peer = -1;
static uint8_t packet[32768+4];
static size_t used;

void tape_bridge_close(void) {
    if (peer >= 0) { close(peer); peer = -1; }
    if (listener >= 0) {
        struct sockaddr_un addr;
        close(listener);
        if (socket_address(&addr)) unlink(addr.sun_path);
        listener = -1;
    }
    used = 0;
}

static bool nonblocking(int fd) {
    int yes = 1;
    return fcntl(fd,F_SETFD,FD_CLOEXEC) == 0 && fcntl(fd,F_SETFL,O_NONBLOCK) == 0
        && setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&yes,sizeof yes) == 0;
}

static bool open_listener(void) {
    struct sockaddr_un addr;
    if (!socket_address(&addr)) return false;
    int fd = socket(AF_UNIX,SOCK_STREAM,0);
    if (fd < 0) return false;
    struct stat info;
    if (lstat(addr.sun_path,&info) == 0 && S_ISSOCK(info.st_mode) && info.st_uid == geteuid())
        unlink(addr.sun_path);
    if (!nonblocking(fd) || bind(fd,(struct sockaddr *)&addr,sizeof addr)
        || chmod(addr.sun_path,0600) || listen(fd,1)) { close(fd); return false; }
    listener = fd;
    return true;
}

// Little-endian native messaging framing, bounded nonblocking reads.
static int receive_packet(unsigned char *out, size_t capacity) {
    for (;;) {
        uint32_t len = 0;
        if (used >= 4) {
            memcpy(&len,packet,4);
            if (!len || len > capacity || len > sizeof packet-4) return -1;
        }
        size_t remain = 4+len-used;
        if (!remain) {
            memcpy(out,packet+4,len);
            used = 0;
            return (int)len;
        }
        ssize_t n = read(peer,packet+used,remain);
        if (n < 0 && (errno == EAGAIN || errno == EINTR)) return 0;
        if (n <= 0) return -1;
        used += (size_t)n;
    }
}

int tape_bridge_read(unsigned char *out, size_t capacity) {
    @autoreleasepool {
        if (listener < 0 && !open_listener()) return -1;
        if (peer < 0) {
            int fd = accept(listener,NULL,NULL);
            if (fd < 0) return errno == EAGAIN || errno == EINTR ? 0 : -1;
            if (!nonblocking(fd) || !paired(fd,@"tape-bridge")) { close(fd); return 0; }
            peer = fd;
        }
        return receive_packet(out,capacity);
    }
}

bool tape_bridge_send(const char *data, size_t length) {
    if (!data || !length || length > 128 || peer < 0) return false;
    uint8_t framed[132];
    uint32_t len = (uint32_t)length;
    memcpy(framed,&len,4);
    memcpy(framed+4,data,length);
    return write(peer,framed,length+4) == (ssize_t)(length+4);
}
#endif
