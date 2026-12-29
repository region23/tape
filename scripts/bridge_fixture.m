// No UI, recording, browser process, Accessibility or external socket.
#include "../native/bridge.m"
#include "../native/call.m"
#include <assert.h>

int main(void) {
    @autoreleasepool {
        assert(control_flags(@"Отключить микрофон (⌘ D)") == Microphone);
        assert(control_flags(@"Включить микрофон") == (Microphone | Muted));
        assert(control_flags(@"Выйти из встречи") == Leave);
        assert(control_flags(@"Выйти") == 0);
        assert(control_flags(@"Войти во встречу") == 0);
        assert(control_flags(@"Отключить звук") == 0);
        assert(control_flags(@"Join call") == 0);
        assert(control_flags(nil) == 0);

        int sockets[2];
        assert(!socketpair(AF_UNIX,SOCK_STREAM,0,sockets));
        peer = sockets[0];
        assert(nonblocking(peer));
        assert(!paired(peer, @"tape-bridge"));
        uint8_t out[32];
        assert(receive_packet(out,sizeof out) == 0);
        // Framing across separate partial reads.
        assert(write(sockets[1], "\x05\0", 2) == 2);
        assert(receive_packet(out,sizeof out) == 0);
        assert(write(sockets[1], "\0\0\"ar", 5) == 5);
        assert(receive_packet(out,sizeof out) == 0);
        assert(write(sockets[1], "m\"\x02\0\0\0{}", 8) == 8);
        assert(receive_packet(out,sizeof out) == 5);
        assert(!memcmp(out,"\"arm\"",5));
        assert(receive_packet(out,sizeof out) == 2);
        assert(!memcmp(out,"{}",2));
        assert(tape_bridge_send("\"go:1\"",6));
        assert(read(sockets[1],out,sizeof out) == 10);
        assert(!memcmp(out,"\x06\0\0\0\"go:1\"",10));
        assert(!tape_bridge_send(NULL,0));
        assert(write(sockets[1], "\xff\xff\xff\xff", 4) == 4);
        assert(receive_packet(out,sizeof out) < 0);
        close(sockets[1]);
        tape_bridge_close();
        assert(peer == -1 && used == 0);
        puts("Native messaging framing and synthetic call labels passed");
    }
}
