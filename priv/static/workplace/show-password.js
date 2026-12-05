document.querySelector("[data-show-password]")?.addEventListener("change", (event) => {
  document.getElementById("work-password").type = event.target.checked ? "text" : "password";
});
