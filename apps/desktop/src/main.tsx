import React, { StrictMode } from "react";
import ReactDOM from "react-dom/client";
import "../../packages/ui/src/globals.css";
import App from "./App";

ReactDOM.createRoot(document.getElementById("root") as HTMLElement).render(
  <React.StrictMode>
    <App />
  </React.StrictMode>,
);
