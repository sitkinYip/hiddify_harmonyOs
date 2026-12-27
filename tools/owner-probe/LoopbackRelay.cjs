// Offline SOCKS5 fixture. Run under node and use an HDC reverse port to
// reach it from the two test apps through Hiddify. Never opens a socket
// towards a destination in the request or records unrelated traffic.
'use strict';
const net = require('node:net');
const addresses = new Map([
  ['c00002ae', 'v4'],
  ['20010db8123456789abcdef0aaaa2222', 'v6']
]);

function receive(socket) {
  let buffer = Buffer.alloc(0);
  let state = 0;
  let family = '';
  socket.on('error', () => socket.destroy());
  socket.setTimeout(5000, () => socket.destroy());
  socket.on('data', chunk => {
    if (chunk.length + buffer.length > 512) return socket.destroy();
    buffer = Buffer.concat([buffer, chunk]);
    if (state === 0) {
      if (buffer.length < 2) return;
      const end = buffer[1] + 2;
      if (buffer.length < end) return;
      if (buffer[0] !== 5 || !buffer.subarray(2, end).includes(0)) return socket.destroy();
      socket.write(Buffer.from([5, 0]));
      buffer = buffer.subarray(end);
      state++;
    }
    if (state === 1) {
      if (buffer.length < 4) return;
      if (buffer[0] !== 5 || ![1, 3].includes(buffer[1]) || buffer[2] !== 0) return socket.destroy();
      const size = buffer[3] === 1 ? 4 : buffer[3] === 4 ? 16 : 0;
      if (!size) return socket.destroy();
      if (buffer.length < size + 6) return;
      if (buffer[1] === 3) {
        // No UDP crosses the USB link. The client has a temporary responder
        // bound only to the phone's own loopback for the two test packets.
        if (buffer.length !== size + 6 || buffer.subarray(4, 4 + size).some(byte => byte !== 0)) {
          return socket.destroy();
        }
        const reply = Buffer.from([5, 0, 0, 1, 127, 0, 0, 1, 0, 0]);
        reply.writeUInt16BE(39419, 8);
        socket.write(reply);
        console.log('udp associate');
        state = 3;
        return;
      }
      family = addresses.get(buffer.subarray(4, 4 + size).toString('hex'));
      if (!family || buffer.readUInt16BE(4 + size) !== 45080) return socket.destroy();
      buffer = buffer.subarray(size + 6);
      state++;
      socket.write(Buffer.from([5, 0, 0, 1, 127, 0, 0, 1, 0, 0]));
    }
    if (state === 2 && buffer.length >= 4) {
      if (!buffer.equals(Buffer.from('HdyA')) && !buffer.equals(Buffer.from('HdyB'))) return socket.destroy();
      console.log(buffer.toString('ascii').slice(3), family, 'relayed');
      state++;
      socket.end('ACK');
    }
  });
}

if (require.main === module) {
  const server = net.createServer(receive);
  server.maxConnections = 24;
  server.listen(39417, '127.0.0.1', () => console.log('ready'));
}
module.exports = { receive };
