"""Sends every UDP packet back. usage: echo.py <port> <seconds>"""
import socket, sys, time
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.bind(("", int(sys.argv[1]))); s.settimeout(1); end = time.time() + float(sys.argv[2])
while time.time() < end:
    try: d, a = s.recvfrom(2000); s.sendto(d, a)
    except TimeoutError: pass
