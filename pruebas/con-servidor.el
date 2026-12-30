;;; con-servidor.el --- Pruebas contra un servidor SSH real  -*- lexical-binding: t; coding: utf-8 -*-
;; Necesita un servidor desechable, con un usuario que pueda usar sudo:
;;   PRUEBA_SERVIDOR=localhost PRUEBA_PUERTO=2222 PRUEBA_USUARIO=ana PRUEBA_CLAVE=... \
;;     emacs -Q --batch -L lisp -l pruebas/con-servidor.el
;; Crea y borra /etc/prueba-sudo-remoto.conf en ese servidor.
(require 'sudo-remoto)

(setq sudo-remoto-metodo (or (getenv "PRUEBA_METODO") "plink")
      sudo-remoto-fichero-datos (expand-file-name "datos.eld" (make-temp-file "sudo-remoto" t)))
(defvar fallos 0)
(defvar pedidas nil "Preguntas de contraseña hechas.")
(defvar respuestas nil "Contraseñas que se teclearán antes de la correcta.")
(defvar si-o-no t)
(defvar dialogo nil "Problema con el que se abrió el diálogo.")
(defun comprobar (nombre ok)
  (unless ok (setq fallos (1+ fallos)))
  (princ (format "%s %s\n" (if ok "OK   " "FALLO") nombre)))
(advice-add 'read-passwd :override
            (lambda (pregunta &rest _)
              (push pregunta pedidas)
              (copy-sequence (or (pop respuestas) (getenv "PRUEBA_CLAVE")))))
(advice-add 'sudo-remoto--si-p :override (lambda (&rest _) si-o-no))
(advice-add 'sudo-remoto-conectar :override (lambda (&optional _ p) (setq dialogo p)))
(defun conexion (&rest cambios)
  (let ((c (list :servidor (getenv "PRUEBA_SERVIDOR") :usuario (getenv "PRUEBA_USUARIO")
                 :puerto (getenv "PRUEBA_PUERTO") :archivo "/etc/prueba-sudo-remoto.conf" :sudo t)))
    (while cambios (setq c (plist-put c (pop cambios) (pop cambios))))
    c))
(defun de-cero () (tramp-cleanup-all-connections) (password-reset) (setq pedidas nil dialogo nil))

(sudo-remoto-mode 1)
;; Archivo nuevo, una sola contraseña
(sudo-remoto-abrir (conexion))
(comprobar "abre un archivo que no existe" (and buffer-file-name (not (file-exists-p buffer-file-name))))
(comprobar "la contraseña se pide una sola vez" (= 1 (length pedidas)))
(comprobar "la pregunta está en español"
           (string-prefix-p (format "Contraseña de %s en %s" (getenv "PRUEBA_USUARIO") (getenv "PRUEBA_SERVIDOR"))
                            (car pedidas)))
(comprobar "sin copias ni bloqueos" (and backup-inhibited (not create-lockfiles)))
(comprobar "un archivo inexistente no va a los recientes" (not (sudo-remoto--recientes)))
(insert "línea uno\n")
(save-buffer)
(comprobar "guarda como root" (equal "root" (file-attribute-user-id (file-attributes buffer-file-name 'string))))
(comprobar "queda en los recientes" (equal (sudo-remoto--recientes) (list (conexion))))
(comprobar "no deja restos en /etc"
           (equal (directory-files (file-name-directory buffer-file-name) nil "prueba-sudo-remoto")
                  '("prueba-sudo-remoto.conf")))
(comprobar "no se guardan contraseñas"
           (not (with-temp-buffer (insert-file-contents sudo-remoto-fichero-datos)
                                  (search-forward (getenv "PRUEBA_CLAVE") nil t))))
(sudo-remoto-anadir-favorito)
(comprobar "favorito añadido" (equal (cdar (sudo-remoto--favoritos)) (conexion)))
(kill-buffer)
;; Carpeta: el archivo elegido en ella va a los recientes
(sudo-remoto-abrir (conexion :archivo "/root/"))
(comprobar "abre una carpeta de root" (derived-mode-p 'dired-mode))
(find-file (concat (file-remote-p default-directory) "/etc/hosts"))
(comprobar "archivo elegido en la carpeta, a recientes"
           (equal (car (sudo-remoto--recientes)) (conexion :archivo "/etc/hosts")))
(kill-buffer)
;; Sin sudo: ofrece abrir como root y conserva los cambios
(setq si-o-no nil)
(sudo-remoto-abrir (conexion :sudo nil))
(comprobar "sin sudo, solo lectura" (not (file-writable-p buffer-file-name)))
(let ((inhibit-read-only t)) (goto-char (point-max)) (insert "cambio sin guardar\n"))
(sudo-remoto-reabrir-como-root)
(comprobar "reabrir conserva los cambios"
           (and (buffer-modified-p) (string-match-p "cambio sin guardar" (buffer-string))))
(save-buffer)
(comprobar "reabierto y guardado como root" (sudo-remoto--ruta-sudo-p buffer-file-name))
(kill-buffer)
(setq si-o-no t)
(sudo-remoto-abrir (conexion :sudo nil :archivo "/etc/shadow"))
(comprobar "archivo ilegible: pasa a root" (sudo-remoto--ruta-sudo-p buffer-file-name))
(kill-buffer)
;; Contraseñas erróneas
(de-cero)
(setq respuestas '("mala"))
(sudo-remoto-abrir (conexion))
(comprobar "tras una contraseña mala, la vuelve a pedir"
           (and buffer-file-name (= 2 (length pedidas)) (string-prefix-p "No es correcta" (car pedidas))))
(kill-buffer)
;; Conexiones imposibles: explica el motivo en el diálogo
(de-cero)
(sudo-remoto-abrir (conexion :puerto "1"))
(comprobar "puerto cerrado" (eq (car dialogo) :puerto))
(sudo-remoto-abrir (conexion :servidor "noexiste.invalid"))
(comprobar "servidor inexistente" (eq (car dialogo) :servidor))
(comprobar "no parte la ventana" (one-window-p))
(when (getenv "PRUEBA_SIN_SUDO")
  (de-cero)
  (sudo-remoto-abrir (conexion :usuario (getenv "PRUEBA_SIN_SUDO")))
  (comprobar "usuario sin sudo" (and (eq (car dialogo) :usuario) (string-match-p "sudo" (cdr dialogo)))))
;; Limpieza
(sudo-remoto-abrir (conexion))
(delete-file buffer-file-name)
(sudo-remoto-desconectar)
(delete-directory (file-name-directory sudo-remoto-fichero-datos) t)
(princ (format "%d fallos\n" fallos))
(kill-emacs (if (zerop fallos) 0 1))
