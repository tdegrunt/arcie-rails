// Built by `rake dummy:tailwind`, which passes the installed mensa gem's path
const mensa = process.env.MENSA_PATH

module.exports = {
  darkMode: "media",
  content: [
    "./app/views/**/*.{erb,html}",
    `${mensa}/app/views/**/*`,
    `${mensa}/app/helpers/**/*`,
    `${mensa}/app/components/**/*`,
    `${mensa}/app/tables/**/*.rb`,
    `${mensa}/app/javascript/**/*.js`,
  ],
  theme: {
    extend: {
      colors: {
        primary: {
          50: "var(--color-primary-50)",
          100: "var(--color-primary-100)",
          200: "var(--color-primary-200)",
          300: "var(--color-primary-300)",
          400: "var(--color-primary-400)",
          500: "var(--color-primary-500)",
          600: "var(--color-primary-600)",
          700: "var(--color-primary-700)",
          800: "var(--color-primary-800)",
          900: "var(--color-primary-900)",
        },
      },
    },
  },
}
