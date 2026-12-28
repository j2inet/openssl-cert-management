const https = require('https');
const fs = require('fs');
const express = require('express');

const dir = '../certificates-purpledoor3.cnf';
const app = express();

// Attach the client's identity to every request.
app.use((req, res, next) => {
  if (!req.socket.authorized) {
    return res.status(401).send('A valid client certificate is required.');
  }
  const cert = req.socket.getPeerCertificate();
  req.clientName  = cert.subject.CN;
  req.clientEmail = cert.subject.emailAddress;
  next();
});

app.get('/', (req, res) => {
  res.send(`Hello, <b>${req.clientName}</b> (${req.clientEmail})`);
});

let port = process.env.port || 9443;
let servername = process.env.servername || "localhost";

console.log('Creating Server on port ', port);
console.log(`https://${servername}}:${port}`);

https.createServer({
  key: fs.readFileSync(`${dir}/server.key`),
  passphrase: process.env.SERVER_KEY_PASSPHRASE, // server.key is encrypted
  cert: fs.readFileSync(`${dir}/server-chain.crt`),
  ca: fs.readFileSync(`${dir}/root-ca.crt`),     // trust only certificates from your root CA
  requestCert: true,                             // ask the browser for a certificate
  rejectUnauthorized: true                       // refuse connections without a valid one
}, app).listen(port);