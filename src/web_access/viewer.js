"use strict";

const byId = (id) => document.getElementById(id);
const status = byId("status");
const desktop = byId("desktop");
const context = desktop.getContext("2d");
const login = byId("login");
const passwordForm = byId("password-form");
const password = byId("password");
const approval = byId("approval");
const twoFactor = byId("two-factor");
const code = byId("code");
const disconnect = byId("disconnect");
const secure = location.protocol === "https:";
byId("insecure").hidden = secure;

const socket = new WebSocket(`${secure ? "wss" : "ws"}://${location.host}/session`);
let connected = false;
let pendingFrame;
let rendering = false;

function send(command) {
  if (socket.readyState === WebSocket.OPEN) {
    socket.send(JSON.stringify(command));
  }
}

async function draw(frame) {
  pendingFrame = frame;
  if (rendering) return;
  rendering = true;
  try {
    while (pendingFrame && connected) {
      const blob = pendingFrame;
      pendingFrame = undefined;
      const bitmap = await createImageBitmap(blob);
      if (connected) {
        if (desktop.width !== bitmap.width || desktop.height !== bitmap.height) {
          desktop.width = bitmap.width;
          desktop.height = bitmap.height;
        }
        context.drawImage(bitmap, 0, 0);
      }
      bitmap.close();
    }
  } catch {
    socket.close();
  } finally {
    rendering = false;
  }
}

socket.addEventListener("message", ({ data }) => {
  if (typeof data !== "string") {
    if (connected) void draw(data);
    return;
  }
  const response = JSON.parse(data);
  switch (response.status) {
    case "ready":
      login.hidden = false;
      passwordForm.hidden = !response.can_use_password;
      approval.hidden = !response.can_request_approval;
      status.textContent = "Choose how to connect.";
      break;
    case "waiting":
      status.textContent = "Waiting for the device to authorize this connection…";
      break;
    case "approval_only":
      passwordForm.hidden = true;
      status.textContent = "Waiting for someone at the device to approve.";
      break;
    case "password":
      login.hidden = false;
      passwordForm.hidden = false;
      status.textContent = response.message;
      password.focus();
      break;
    case "two_factor":
      login.hidden = true;
      twoFactor.hidden = false;
      status.textContent = response.message;
      code.focus();
      break;
    case "connected":
      connected = true;
      login.hidden = true;
      twoFactor.hidden = true;
      desktop.hidden = false;
      disconnect.hidden = false;
      status.textContent = "Connected";
      desktop.focus();
      break;
    case "error":
      status.textContent = response.message;
      break;
  }
});

socket.addEventListener("close", () => {
  connected = false;
  pendingFrame = undefined;
  login.hidden = true;
  twoFactor.hidden = true;
  desktop.hidden = true;
  disconnect.hidden = true;
  context.clearRect(0, 0, desktop.width, desktop.height);
  status.textContent = `${status.textContent === "Connected" ? "" : status.textContent + " "}Disconnected. Reload to reconnect.`;
});

passwordForm.addEventListener("submit", (event) => {
  event.preventDefault();
  send({ type: "connect", password: password.value });
  password.value = "";
});
approval.addEventListener("click", () => send({ type: "connect", password: null }));
twoFactor.addEventListener("submit", (event) => {
  event.preventDefault();
  send({ type: "two_factor", code: code.value });
  code.value = "";
});
disconnect.addEventListener("click", () => socket.close());
desktop.addEventListener("contextmenu", (event) => event.preventDefault());

function pointer(event, action) {
  if (!connected) return;
  const bounds = desktop.getBoundingClientRect();
  const x = (event.clientX - bounds.left) / bounds.width;
  const y = (event.clientY - bounds.top) / bounds.height;
  const button = action === "move" ? null : event.button;
  send({ type: "mouse", event: action, button, x, y });
}

const buttons = new Map();
desktop.addEventListener("pointermove", (event) => pointer(event, "move"));
desktop.addEventListener("pointerdown", (event) => {
  desktop.focus();
  desktop.setPointerCapture(event.pointerId);
  pointer(event, "move");
  pointer(event, "down");
  buttons.set(event.button, event);
  event.preventDefault();
});
desktop.addEventListener("pointerup", (event) => {
  pointer(event, "up");
  buttons.delete(event.button);
});
desktop.addEventListener("pointercancel", releaseInput);
desktop.addEventListener("wheel", (event) => {
  if (!connected) return;
  send({ type: "mouse", event: "wheel", x: -event.deltaX, y: -event.deltaY });
  event.preventDefault();
}, { passive: false });

const keys = new Map();
function keyboard(event, down) {
  if (!connected || event.isComposing) return;
  const key = down ? event.key : keys.get(event.code);
  if (key === undefined) return;
  const modifiers = [];
  if (event.altKey && key !== "Alt") modifiers.push(1);
  if (event.ctrlKey && key !== "Control") modifiers.push(4);
  if (event.metaKey && key !== "Meta") modifiers.push(23);
  if (event.shiftKey && key !== "Shift") modifiers.push(29);
  send({ type: "key", key, down, modifiers });
  if (down) keys.set(event.code, key);
  else keys.delete(event.code);
  event.preventDefault();
}
function releaseInput() {
  for (const key of keys.values()) send({ type: "key", key, down: false, modifiers: [] });
  keys.clear();
  for (const event of buttons.values()) pointer(event, "up");
  buttons.clear();
}
desktop.addEventListener("keydown", (event) => keyboard(event, true));
desktop.addEventListener("keyup", (event) => keyboard(event, false));
desktop.addEventListener("blur", releaseInput);
