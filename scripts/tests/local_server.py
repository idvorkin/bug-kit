"""The web server a test puts on this computer in place of the Cockpit."""

import http.server
import socketserver


class LocalServer(http.server.ThreadingHTTPServer):
    def server_bind(self):
        # HTTPServer also looks up the address's name here, and on GitHub's Macs that lookup can take 35 s to fail.
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address
