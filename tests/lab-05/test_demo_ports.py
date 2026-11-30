import errno
import socket
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "labs" / "05-integrate" / "demo-app"))
from app import bind_server_socket


class DemoPortTests(unittest.TestCase):
    def test_occupied_port_uses_next_available_port(self):
        with socket.create_server(("127.0.0.1", 0)) as occupied:
            port = occupied.getsockname()[1]
            with bind_server_socket("127.0.0.1", port, allow_fallback=True) as selected:
                self.assertGreater(selected.getsockname()[1], port)
                with socket.create_connection(selected.getsockname(), timeout=2):
                    pass

    def test_cloud_mode_does_not_change_port(self):
        with socket.create_server(("127.0.0.1", 0)) as occupied:
            with self.assertRaises(OSError):
                bind_server_socket("127.0.0.1", occupied.getsockname()[1], allow_fallback=False)

    def test_only_address_in_use_is_retried(self):
        error = OSError(errno.EACCES, "Access denied")
        with patch("app.socket.create_server", side_effect=error) as create:
            with self.assertRaises(OSError) as raised:
                bind_server_socket("127.0.0.1", 8080, allow_fallback=True)
        self.assertIs(raised.exception, error)
        create.assert_called_once()

    def test_last_port_failure_is_not_retried(self):
        with patch("app.socket.create_server", side_effect=OSError(errno.EADDRINUSE, "In use")) as create:
            with self.assertRaises(OSError):
                bind_server_socket("127.0.0.1", 65535, allow_fallback=True)
        create.assert_called_once()


if __name__ == "__main__":
    unittest.main()
