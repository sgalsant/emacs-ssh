;;; site-start.el --- Emacs portable para editar archivos remotos con sudo  -*- lexical-binding: t; coding: utf-8 -*-

;;; Commentary:

;; Emacs carga este archivo automáticamente al arrancar, ANTES de la
;; configuración personal de cada usuario (%APPDATA%\.emacs.d\init.el),
;; que puede cambiar cualquier cosa de lo que se ajusta aquí.
;;
;; Lo instala «instalar.bat» en share\emacs\site-lisp\ junto a sudo-remoto.el.

;;; Code:

;; Si la distribución de Emacs ya traía su propio site-start.el, el
;; instalador lo renombró a site-start-original.el: se carga primero.
(load "site-start-original" t t)

;;;; 1. plink.exe va en la carpeta bin, junto a runemacs.exe

(let* ((bin (directory-file-name invocation-directory))
       (bin-sistema (if (eq system-type 'windows-nt)
                        (subst-char-in-string ?/ ?\\ bin)
                      bin)))
  (add-to-list 'exec-path bin)
  ;; TRAMP lanza plink a través de la consola de Windows, que usa PATH.
  (unless (member bin-sistema (split-string (or (getenv "PATH") "") path-separator))
    (setenv "PATH" (concat bin-sistema path-separator (getenv "PATH")))))

;;;; 2. Conexiones remotas (TRAMP)

(with-eval-after-load 'tramp
  (when (eq system-type 'windows-nt)
    (setq tramp-default-method "plink"))
  ;; No esperar indefinidamente si el servidor no responde.
  (setq tramp-connection-timeout 30))

;;;; 3. Archivos nuevos en UTF-8 con saltos de línea de Unix (LF)
;; Los archivos que ya existen conservan su formato.

(setq-default buffer-file-coding-system 'utf-8-unix)

;;;; 4. Comodidad para quien viene de otros editores de Windows

;; Ctrl+C copiar, Ctrl+X cortar, Ctrl+V pegar, Ctrl+Z deshacer.
(cua-mode 1)
;; Ctrl+S guardar (en Emacs, Ctrl+S es buscar; buscar pasa a Ctrl+F).
(global-set-key (kbd "C-s") #'save-buffer)
(global-set-key (kbd "C-f") #'isearch-forward)
(define-key isearch-mode-map (kbd "C-f") #'isearch-repeat-forward)

;; Emacs ignora este ajuste si se hace directamente en site-start.el.
(add-hook 'after-init-hook (lambda () (setq inhibit-startup-screen t)))
(setq initial-scratch-message
      ";; Emacs portable con «Sudo remoto».
;;
;;   Ctrl+C s   Conectar con un servidor y abrir un archivo
;;   Ctrl+C S   Reabrir como root el archivo actual
;;   Ctrl+S     Guardar          Ctrl+F   Buscar
;;
;; También tienes todo en el menú «Sudo remoto» de arriba.

")

;;;; 5. Extensión «Sudo remoto»: diálogo de conexión, menú y atajos

(when (require 'sudo-remoto nil t)
  (sudo-remoto-mode 1))

;;; site-start.el ends here
