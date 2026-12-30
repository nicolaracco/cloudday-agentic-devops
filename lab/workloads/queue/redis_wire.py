"""Small, single-connection RESP client for the deliberately narrow Lab queue."""
import socket


class RedisError(RuntimeError):
    pass


class Redis:
    def __init__(self, host, port=6379):
        self.socket = socket.create_connection((host, port), timeout=5)
        self.stream = self.socket.makefile('rb')

    def close(self):
        self.stream.close()
        self.socket.close()

    def __call__(self, *args):
        parts = [a if isinstance(a, bytes) else str(a).encode() for a in args]
        self.socket.sendall(b'*%d\r\n' % len(parts) + b''.join(
            b'$%d\r\n' % len(p) + p + b'\r\n' for p in parts))
        return self.read()

    def read(self):
        line = self.stream.readline()
        if not line:
            raise ConnectionError('Redis connection closed')
        tag, value = line[:1], line[1:-2]
        if tag == b'-':
            raise RedisError(value.decode())
        if tag == b'+':
            return value.decode()
        if tag == b':':
            return int(value)
        if tag == b'$':
            size = int(value)
            if size == -1:
                return None
            data = self.stream.read(size)
            if self.stream.read(2) != b'\r\n':
                raise ConnectionError('Truncated Redis response')
            return data.decode()
        if tag == b'*':
            return None if int(value) == -1 else [self.read() for _ in range(int(value))]
        raise ConnectionError('Invalid Redis response')
