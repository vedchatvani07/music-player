import React from "react";
import ReactDOM from "react-dom/client";
import "../../../packages/ui/src/globals.css";
import App from "./App";

if (typeof window !== 'undefined') {
  window.addEventListener('contextmenu', (e) => {
    if (e.target instanceof HTMLInputElement || e.target instanceof HTMLTextAreaElement) {
      return;
    }
    e.preventDefault();
  });
}

ReactDOM.createRoot(document.getElementById("root") as HTMLElement).render(
  <React.StrictMode>
    <App />
  </React.StrictMode>,
);
