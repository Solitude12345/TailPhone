package app.tailphone.direct.host;
import app.tailphone.direct.host.IHostEvents;
interface IHostBridge {
    void initialize(IHostEvents events) = 0;
    String request(String json) = 1;
    oneway void pcm(in byte[] frame) = 2;
    void disconnect() = 3;
    void destroy() = 16777114;
}
