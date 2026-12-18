# Lanceur du décodeur vhs-teletext (garde __main__ indispensable pour multiprocessing sous Windows)
import sys
if __name__ == "__main__":
    import multiprocessing
    multiprocessing.freeze_support()
    # « spawn » partout (défaut sur Mac et Windows) : sous Linux, « fork » bloque le décodage à plusieurs processus
    multiprocessing.set_start_method("spawn", force=True)
    from teletext.cli.teletext import teletext
    sys.argv[0] = "teletext"
    teletext()
